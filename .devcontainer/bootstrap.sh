#!/usr/bin/env bash
# 在 Codespace 内拉起 Radar 全栈（幂等，可重复执行）
set -e
WORK=/workspaces/radar-stack
mkdir -p "$WORK/plugins"
cd "$WORK"
[ -d radar ] || git clone --depth 1 https://gitee.com/freshday/radar.git radar
if ! docker info >/dev/null 2>&1; then
  sleep 10
fi
cat > .env <<EOF
MYSQL_ROOT_PASSWORD=RadarDemo2026x
MONGO_PASSWORD=RadarDemo2026x
REDIS_PASSWORD=RadarDemo2026x
RADAR_AI_SECRET=RadarDemo2026x
SERVICE_TOKEN=RadarDemo2026x
EOF
cat > docker-compose.yml <<'YML'
services:
  mysql:
    image: mysql:8.0
    restart: always
    environment:
      MYSQL_ROOT_PASSWORD: RadarDemo2026x
      MYSQL_DATABASE: radar
    command: ["--innodb-buffer-pool-size=96M"]
    volumes:
      - ./radar/sql:/docker-entrypoint-initdb.d:ro
      - mysql-data:/var/lib/mysql
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost", "-pRadarDemo2026x"]
      interval: 5s
      timeout: 5s
      retries: 40

  mongo:
    image: mongo:4.4
    restart: always
    environment:
      MONGO_INITDB_ROOT_USERNAME: admin
      MONGO_INITDB_ROOT_PASSWORD: RadarDemo2026x
    command: ["--wiredTigerCacheSizeGB", "0.5"]
    volumes: [mongo-data:/data/db]

  redis:
    image: redis:7-alpine
    restart: always
    command: ["redis-server", "--requirepass", "RadarDemo2026x", "--maxmemory", "256mb"]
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
      SPRING_DATASOURCE_PASSWORD: RadarDemo2026x
      SPRING_DATA_MONGODB_URI: mongodb://admin:RadarDemo2026x@mongo:27017/radar?authSource=admin
      SPRING_DATA_REDIS_HOST: redis
      SPRING_DATA_REDIS_PASSWORD: RadarDemo2026x
      ELASTICSEARCH_URL: http://es:9200
      RADAR_AI_SECRET: RadarDemo2026x
      SPRING_APPLICATION_JSON: '{"sys":{"conf":{"captcha-enabled":false,"service-token":"","es-retention-days":7}}}'
      MOBILE_INFO_PATH: /radar/resources/moble_info.csv
      IP2REGION_DB_PATH: /radar/resources/ip2region.db
      SYSCONF_WORKDIR: /radar/workdir
    ports:
      - "0.0.0.0:6580:6580"

volumes:
  mysql-data: {}
  mongo-data: {}
  redis-data: {}
  es-data: {}
YML
docker compose up -d
echo "[bootstrap] compose started, waiting for radar on :6580"
for i in $(seq 1 60); do
  if curl -sf -m 3 -o /dev/null http://127.0.0.1:6580/ ; then echo "[bootstrap] radar READY"; exit 0; fi
  sleep 10
done
echo "[bootstrap] radar not ready yet, check docker compose logs app"
