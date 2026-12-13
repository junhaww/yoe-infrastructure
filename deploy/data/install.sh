#!/usr/bin/env bash
# DB/캐시 노드 구성. 이미 떠 있는 컨테이너는 설정이 바뀐 경우에만 다시 만든다(불필요한 DB 재시작 방지).
set -Eeuo pipefail
set -a; . /etc/yoe/node.env; set +a

install -d -m 755 /srv/pg
# DB 서버 인증서 (자체 서명, 노드별). 컨테이너의 postgres(uid 999)가 읽는다
if [ ! -s /srv/pg-tls/server.key ]; then
  install -d -m 750 /srv/pg-tls
  openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=${NODE_NAME}.yoe.internal" \
    -addext "subjectAltName=IP:${NODE_IP}" -keyout /srv/pg-tls/server.key -out /srv/pg-tls/server.crt 2>/dev/null
fi
chown -R 999:999 /srv/pg-tls
chmod 600 /srv/pg-tls/server.key
cd /opt/yoe/deploy/data
chmod 755 pg-node.sh initdb/*.sh

profiles=()
[ "${RUN_CACHE:-false}" = "true" ] && profiles=(--profile cache)

docker compose --env-file /etc/yoe/node.env "${profiles[@]}" pull -q
docker compose --env-file /etc/yoe/node.env "${profiles[@]}" up -d --remove-orphans

# primary 는 곧바로, standby 는 상대가 준비된 뒤 복제를 마쳐야 응답한다
for i in $(seq 1 300); do
  if docker compose exec -T postgres pg_isready -h 127.0.0.1 -U postgres -q; then
    role=$(docker compose exec -T postgres psql -U postgres -tAX -c 'select case when pg_is_in_recovery() then $$standby$$ else $$primary$$ end')
    echo "[data] postgres ready after ${i}s as ${role}"
    exit 0
  fi
  sleep 2
done
echo "[data] postgres not ready" >&2
docker compose logs --tail 80 postgres >&2
exit 1
