#!/usr/bin/env bash
# ============================================================
# Radar 反欺诈引擎 · 公网一键部署脚本（v8）
# 用法：
#   bash radar-install.sh                    # IP:80 快速跑通（演示模式，验证码关闭）
#   bash radar-install.sh radar.abc.com      # 域名 + 自动 HTTPS（演示模式）
#   CAPTCHA=true bash radar-install.sh 域名   # 生产模式：验证码开启
# 依赖：Linux + Docker（脚本会自动装）+ 80/443 可入站
# ============================================================
set -uo pipefail

DOMAIN="${1:-}"
SITE_ADDR="${DOMAIN:-:80}"
DIR="${RADAR_DIR:-$PWD/radar-stack}"
CAPTCHA="${CAPTCHA:-false}"        # 演示默认关；生产用 CAPTCHA=true
BASIC_USER="${BASIC_USER:-radar}"
DEMO="${DEMO:-1}"

say(){ printf "\n\033[1;36m==> %s\033[0m\n" "$*"; }
warn(){ printf "\033[1;33m[!] %s\033[0m\n" "$*"; }
die(){ printf "\033[1;31m[x] %s\033[0m\n" "$*"; exit 1; }
rand(){ if command -v openssl >/dev/null 2>&1; then openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22; else head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-22; fi; }

# ---------- 0. 基础环境 ----------
say "0/7 检查 Docker"
SUDO=""
if [ "$(id -u)" != "0" ]; then command -v sudo >/dev/null 2>&1 && SUDO="sudo" || warn "非 root 且无 sudo，Docker 安装/启动可能失败"; fi
if ! command -v docker >/dev/null 2>&1; then
  say "未装 Docker，开始安装（get.docker.com 官方脚本）"
  curl -fsSL https://get.docker.com | $SUDO sh || die "Docker 安装失败，请手动装 docker + compose 插件后重跑"
  $SUDO systemctl enable --now docker 2>/dev/null || $SUDO service docker start 2>/dev/null || true
fi
docker compose version >/dev/null 2>&1 || {
  say "安装 compose 插件"
  $SUDO apt-get install -y docker-compose-plugin >/dev/null 2>&1 || $SUDO yum install -y docker-compose-plugin >/dev/null 2>&1 || true
}
docker compose version >/dev/null 2>&1 || die "缺 docker compose 插件，请先安装"
docker info >/dev/null 2>&1 || die "Docker 守护进程未运行（systemctl start docker）"

# ---------- 1. 目录与源码 ----------
say "1/7 准备目录 $DIR"
mkdir -p "$DIR/plugins" "$DIR/data"
cd "$DIR" || die "无法进入 $DIR"
if [ ! -d radar/.git ]; then
  git clone --depth 1 https://gitee.com/freshday/radar.git radar 2>/dev/null \
    || git clone --depth 1 https://github.com/wfh45678/radar.git radar \
    || die "拉取 Radar 源码失败（网络不通 gitee/github）"
fi
VER=$(grep -m1 "<version>" radar/pom.xml | sed 's/.*<version>\(.*\)<\/version>.*/\1/')
say "源码版本：$VER"

# ---------- 2. 口令 ----------
say "2/7 生成随机口令"
MYSQL_PW=$(rand); MONGO_PW=$(rand); REDIS_PW=$(rand); AI_SECRET=$(rand); SVC_TOKEN=$(rand)
BASIC_PLAIN=$(rand | cut -c1-14)
BASIC_HASH=$(docker run --rm caddy:2-alpine caddy hash-password --plaintext "$BASIC_PLAIN" 2>/dev/null | tail -1)
[ -n "$BASIC_HASH" ] || die "生成 Basic Auth 口令哈希失败（拉不到 caddy 镜像？）"

# ---------- 3. 配置 ----------
say "3/7 写 .env / Caddyfile / docker-compose.yml"
cat > .env <<EOF
MYSQL_ROOT_PASSWORD=$MYSQL_PW
MONGO_PASSWORD=$MONGO_PW
REDIS_PASSWORD=$REDIS_PW
RADAR_AI_SECRET=$AI_SECRET
SERVICE_TOKEN=$SVC_TOKEN
SITE_ADDR=$SITE_ADDR
BASIC_USER=$BASIC_USER
BASIC_HASH=$BASIC_HASH
CAPTCHA=$CAPTCHA
EOF

cat > Caddyfile <<'EOF'
{$SITE_ADDR} {
	encode gzip zstd
	@upload path /services/v1/upload /services/v1/upload/*
	handle @upload {
		reverse_proxy app:6580
	}
	handle {
		basicauth {
			{$BASIC_USER} {$BASIC_HASH}
		}
		reverse_proxy app:6580 {
			flush_interval -1
		}
	}
	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options nosniff
		Referrer-Policy no-referrer
		-Server
	}
}
EOF

cat > docker-compose.yml <<'YML'
services:
  mysql:
    image: mysql:8.0
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      MYSQL_DATABASE: radar
    command: ["--innodb-buffer-pool-size=128M"]
    volumes:
      - ./radar/sql:/docker-entrypoint-initdb.d:ro
      - mysql-data:/var/lib/mysql
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost", "-p${MYSQL_ROOT_PASSWORD}"]
      interval: 5s
      timeout: 5s
      retries: 40

  mongo:
    image: mongo:4.4
    restart: always
    environment:
      MONGO_INITDB_ROOT_USERNAME: admin
      MONGO_INITDB_ROOT_PASSWORD: ${MONGO_PASSWORD}
    command: ["--wiredTigerCacheSizeGB", "0.5"]
    volumes: [mongo-data:/data/db]

  redis:
    image: redis:7-alpine
    restart: always
    command: ["redis-server", "--requirepass", "${REDIS_PASSWORD}", "--maxmemory", "256mb"]
    volumes: [redis-data:/data]

  es:
    image: docker.elastic.co/elasticsearch/elasticsearch:8.18.8
    restart: always
    environment:
      discovery.type: single-node
      xpack.security.enabled: "false"
      xpack.ml.enabled: "false"
      ES_JAVA_OPTS: -Xms512m -Xmx512m
    volumes: [es-data:/usr/share/elasticsearch/data]

  app:
    image: ghcr.io/wfh45678/radar:latest
    restart: always
    depends_on:
      mysql: { condition: service_healthy }
      mongo: { condition: service_started }
      redis: { condition: service_started }
      es: { condition: service_started }
    environment:
      SPRING_DATASOURCE_URL: jdbc:mysql://mysql:3306/radar?useUnicode=true&characterEncoding=UTF-8&serverTimezone=GMT%2B8&useSSL=false&allowPublicKeyRetrieval=true
      SPRING_DATASOURCE_USERNAME: root
      SPRING_DATASOURCE_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      SPRING_DATA_MONGODB_URI: mongodb://admin:${MONGO_PASSWORD}@mongo:27017/radar?authSource=admin
      SPRING_DATA_REDIS_HOST: redis
      SPRING_DATA_REDIS_PASSWORD: ${REDIS_PASSWORD}
      ELASTICSEARCH_URL: http://es:9200
      RADAR_AI_SECRET: ${RADAR_AI_SECRET}
      SPRING_APPLICATION_JSON: '{"sys":{"conf":{"captcha-enabled":${CAPTCHA},"service-token":"${SERVICE_TOKEN}","es-retention-days":30}}}'
      MOBILE_INFO_PATH: /radar/resources/moble_info.csv
      IP2REGION_DB_PATH: /radar/resources/ip2region.db
      SYSCONF_WORKDIR: /radar/workdir
      RADAR_PLUGINS_DIR: /radar/plugins
    volumes: [./plugins:/radar/plugins]
    ports: ["127.0.0.1:6580:6580"]

  caddy:
    image: caddy:2-alpine
    restart: always
    depends_on: [app]
    environment:
      SITE_ADDR: ${SITE_ADDR}
      BASIC_USER: ${BASIC_USER}
      BASIC_HASH: ${BASIC_HASH}
    ports: ["80:80", "443:443"]
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy-data:/data
      - caddy-config:/config

volumes:
  mysql-data: {}
  mongo-data: {}
  redis-data: {}
  es-data: {}
  caddy-data: {}
  caddy-config: {}
YML

# ---------- 4. 启动 ----------
say "4/7 启动容器（首次拉镜像 5-10 分钟，请耐心等）"
docker compose up -d 2>&1 | tail -20 || die "容器启动失败，执行 docker compose logs 查看"

say "5/7 等待 Radar 就绪（最多 10 分钟）"
READY=0
for i in $(seq 1 60); do
  if curl -sf -m 3 -o /dev/null http://127.0.0.1:6580/ 2>/dev/null; then READY=1; break; fi
  sleep 10; printf "."
done
echo
if [ "$READY" != "1" ]; then
  docker compose ps
  docker compose logs --tail 40 app
  die "Radar 未就绪：把上面日志发我，或看 docker compose logs app"
fi
echo "Radar 已就绪 ✅"

# ---------- 5. 演示链路（可选） ----------
GUID=""; SID=""
if [ "$DEMO" = "1" ]; then
  say "6/7 自动建场景 + 发事件 + 验证决策（演示模式）"
  login(){ curl -s -X POST "$1/services/v1/user/login" -F "loginName=admin" -F "passwd=123456" -F "captcha=0000"; }
  LOGIN=$(login http://127.0.0.1:6580)
  TOKEN=$(echo "$LOGIN" | sed -n 's/.*"x-auth-token":"\([^"]*\)".*/\1/p')
  if [ -z "$TOKEN" ]; then
    warn "自动登录失败（验证码可能开着），跳过自动验证，登录后手动导入模板即可"
    echo "  登录返回：$(echo "$LOGIN" | head -c 160)"
  else
    IMP=$(curl -s -X POST -H "x-auth-token: $TOKEN" "http://127.0.0.1:6580/services/v1/scenario/templates/transaction-risk/import?label=public-demo")
    SID=$(echo "$IMP" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
    GUID=$(curl -s -H "x-auth-token: $TOKEN" "http://127.0.0.1:6580/services/v1/scenario/$SID" | sed -n 's/.*"guid":"\([^"]*\)".*/\1/p')
    if [ -n "$GUID" ]; then
      curl -s -o /dev/null -X POST -H "x-auth-token: $TOKEN" "http://127.0.0.1:6580/services/v1/scenario/build/$SID"
      curl -s -o /dev/null -X POST -H "x-auth-token: $TOKEN" "http://127.0.0.1:6580/services/v1/scenario/enable/$SID"
      NOW_MS=$(( $(date +%s) * 1000 ))
      echo "  场景 id=$SID guid=$GUID"
      RESP=$(curl -s -X POST http://127.0.0.1:6580/services/v1/upload -H "Content-Type: application/json" \
        -d "{\"guid\":\"$GUID\",\"reqId\":\"selfcheck-$NOW_MS\",\"jsonInfo\":{\"eventId\":\"selfcheck-$NOW_MS\",\"eventTime\":$NOW_MS,\"userId\":\"u-demo\",\"amount\":9800,\"userIP\":\"45.32.11.22\",\"deviceId\":\"d-demo\",\"mobile\":\"13800138000\"}}")
      echo "  决策返回："
      echo "$RESP" | python3 -c "import json,sys;d=json.load(sys.stdin);print('   ',json.dumps(d.get('strategies',{}),ensure_ascii=False))" 2>/dev/null \
        || echo "   $(echo "$RESP" | head -c 300)"
    else
      warn "模板导入或 guid 读取失败，跳过自动验证"
    fi
  fi
fi

# ---------- 6. 汇总 ----------
say "7/7 完成"
if [ "$SITE_ADDR" = ":80" ]; then IP=$(curl -s -m 5 https://api.ipify.org 2>/dev/null || curl -s -m 5 https://ifconfig.me 2>/dev/null || echo 你的服务器IP); IP=$(printf "%s" "$IP" | tr -dc "0-9." ); case "$IP" in *.*.*.*) ;; *) IP="你的服务器IP";; esac; URL="http://$IP/"; else URL="https://$DOMAIN/"; fi
EX_CURL=""
if [ -n "$GUID" ]; then
  TS_MS=$(( $(date +%s) * 1000 ))
  EX_CURL="  可直接验证（复制即用）：
  curl -X POST ${URL}services/v1/upload -H \"Content-Type: application/json\" -d '{\"guid\":\"$GUID\",\"reqId\":\"t1\",\"jsonInfo\":{\"eventId\":\"t1\",\"eventTime\":$TS_MS,\"userId\":\"u1\",\"amount\":9800,\"userIP\":\"45.32.11.22\",\"deviceId\":\"d1\",\"mobile\":\"13800138000\"}}'"
fi
cat <<EOF

============================================================
后台地址：$URL
三层口令（务必保存）：
  ① 浏览器弹窗 Basic Auth ：$BASIC_USER / $BASIC_PLAIN
  ② Radar 后台登录        ：admin / 123456       ← 登录后立刻改
  ③ 数据库 root 口令       ：$MYSQL_PW            （在 $DIR/.env）
决策 API（已免口令，可直接给 App 调）：
  POST ${URL}services/v1/upload
$EX_CURL
============================================================
$( [ "$CAPTCHA" = "false" ] && printf '\033[1;33m注意：当前是演示模式（登录验证码关闭）。验收完请执行：\n  sed -i "s/CAPTCHA=.*/CAPTCHA=true/" .env && docker compose up -d app\n并到后台改掉 admin 口令。\033[0m\n' )
常用命令（在 $DIR 下）：
  docker compose ps            # 容器状态
  docker compose logs -f app   # 应用日志
  docker compose restart app   # 改完配置重启
  docker compose down          # 全停
============================================================
EOF
