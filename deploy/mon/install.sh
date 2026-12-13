#!/usr/bin/env bash
# 모니터링 노드 구성: Prometheus, Alertmanager, Grafana, blackbox, DB 감시기, 경보 기록기, 백업
set -Eeuo pipefail
set -a; . /etc/yoe/node.env; set +a

cd /opt/yoe/deploy/mon
install -d -o 65534 -g 65534 /srv/prometheus
install -d -o 65534 -g 65534 /srv/alertmanager
install -d -o 472 -g 0 /srv/grafana
install -d -m 750 /srv/backups
install -d -m 750 /srv/mockpg
install -d -m 755 -o 10002 -g 10002 /var/log/yoe   # ops 컨테이너(uid 10002)가 기록

python3 render.py   # rendered/prometheus.yml 생성 (노드 IP 목록 반영)

# 백업: 호스트 서비스 (Ubuntu 24.04 의 postgresql-client-16 + openssl)
DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -q --no-install-recommends postgresql-client-16 >/dev/null
cat > /etc/systemd/system/yoe-backup.service <<'UNIT'
[Unit]
Description=YoE logical backup loop
After=network-online.target
[Service]
Type=simple
ExecStart=/opt/yoe/deploy/mon/backup/backup-loop.sh
Restart=always
RestartSec=10
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable yoe-backup >/dev/null
systemctl restart yoe-backup

# S3: 접근 기록 중앙 수집 서버 (rsyslog TCP 6514) + 1년 이상 보존
bash /opt/yoe/deploy/mon/audit-server.sh

docker compose --env-file /etc/yoe/node.env pull -q --ignore-buildable
docker compose --env-file /etc/yoe/node.env build -q
# 설정 파일이 바뀌어도 컨테이너가 다시 읽도록 다시 만든다 (데이터는 /srv 에 남는다)
docker compose --env-file /etc/yoe/node.env up -d --remove-orphans --force-recreate

for i in $(seq 1 60); do
  if curl -fsS -m 2 http://127.0.0.1:9090/-/ready >/dev/null && curl -fsS -m 2 http://127.0.0.1:3000/api/health >/dev/null; then
    echo "[mon] prometheus + grafana ready after ${i}s"; exit 0
  fi
  sleep 2
done
echo "[mon] not ready" >&2
docker compose ps >&2
exit 1
