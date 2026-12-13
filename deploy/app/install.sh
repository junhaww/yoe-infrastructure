#!/usr/bin/env bash
# API 서버 구성: 앱 이미지를 VM 안에서 빌드하고 compose 로 띄운다.
set -Eeuo pipefail
set -a; . /etc/yoe/node.env; set +a

rm -rf /opt/yoe/app.new
cp -r /tmp/yoe/app /opt/yoe/app.new
rm -rf /opt/yoe/app && mv /opt/yoe/app.new /opt/yoe/app

# 서버 인증서 (자체 서명). 운영이라면 사설 CA 또는 공인 인증서로 바꾼다 (REPORT 6장)
if [ ! -s /srv/app-tls/server.key ]; then
  install -d -m 750 /srv/app-tls
  openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=yoe-shop" \
    -addext "subjectAltName=IP:${NODE_IP}" -keyout /srv/app-tls/server.key -out /srv/app-tls/server.crt 2>/dev/null
fi
chown -R 10001:10001 /srv/app-tls
chmod 600 /srv/app-tls/server.key

cd /opt/yoe/deploy/app
docker compose --env-file /etc/yoe/node.env build --pull -q
docker compose --env-file /etc/yoe/node.env up -d --remove-orphans

for i in $(seq 1 60); do
  if curl -fsSk -m 2 https://127.0.0.1:8443/healthz >/dev/null; then
    echo "[app] healthy after ${i}s"; exit 0
  fi
  sleep 1
done
echo "[app] not healthy" >&2
docker compose logs --tail 50 >&2
exit 1
