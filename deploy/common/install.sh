#!/usr/bin/env bash
# 모든 노드 공통 구성. terraform_data(provision.tf) 가 root 로 실행한다.
#   사용법: install.sh <app|data|mon>
# 여러 번 실행해도 결과가 같도록(멱등) 작성한다.
set -Eeuo pipefail

ROLE="${1:?role required}"
SRC=/tmp/yoe
STATE=/var/lib/yoe
mkdir -p "$STATE" /etc/yoe /opt/yoe /var/log/yoe
echo "fail" > "$STATE/provision.status"
trap 'echo "[install] failed at line $LINENO" >&2' ERR

log() { echo "[install] $(date -u +%FT%TZ) $*"; }

install -m 600 -o root -g root "$SRC/node.env" /etc/yoe/node.env
set -a; . /etc/yoe/node.env; set +a

# 배포 파일을 고정 위치로 옮긴다 (재부팅 뒤에도 compose 파일이 남아 있어야 한다)
rm -rf /opt/yoe/deploy.new
cp -r "$SRC/deploy" /opt/yoe/deploy.new
rm -rf /opt/yoe/deploy && mv /opt/yoe/deploy.new /opt/yoe/deploy
find /opt/yoe/deploy -name '*.sh' -exec chmod 755 {} +

log "packages"
export DEBIAN_FRONTEND=noninteractive
for i in 1 2 3 4 5; do
  apt-get -o DPkg::Lock::Timeout=300 update -q && break
  log "apt update retry $i"; sleep 10
done
apt-get -o DPkg::Lock::Timeout=300 install -y -q --no-install-recommends \
  docker.io docker-compose-v2 prometheus-node-exporter chrony ufw jq curl ca-certificates \
  gettext-base python3 iproute2 >/dev/null

# 컨테이너 로그는 journald 로 보낸다 (docker logs 그대로 사용 가능, S3 에서 rsyslog 로 중앙 수집)
install -d /etc/docker
cat > /etc/docker/daemon.json <<'JSON'
{ "log-driver": "journald", "log-opts": { "tag": "{{.Name}}" } }
JSON
install -d /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=1G\nForwardToSyslog=yes\n' > /etc/systemd/journald.conf.d/yoe.conf
systemctl restart systemd-journald
systemctl enable docker >/dev/null
systemctl restart docker

# node_exporter: textfile collector 디렉터리는 Ubuntu 패키지 기본값을 쓴다
install -d -o prometheus -g prometheus /var/lib/prometheus/node-exporter
systemctl enable --now prometheus-node-exporter >/dev/null

log "egress watch"
install -m 755 /opt/yoe/deploy/common/egress-watch.py /usr/local/bin/yoe-egress-watch
cat > /etc/systemd/system/yoe-egress-watch.service <<'EOF'
[Unit]
Description=YoE egress watch (writes node_exporter textfile metrics)
[Service]
Type=oneshot
EnvironmentFile=/etc/yoe/node.env
ExecStart=/usr/local/bin/yoe-egress-watch
EOF
cat > /etc/systemd/system/yoe-egress-watch.timer <<'EOF'
[Unit]
Description=Run egress watch every 15s
[Timer]
OnBootSec=30s
OnUnitActiveSec=15s
AccuracySec=1s
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now yoe-egress-watch.timer >/dev/null

log "access separation / audit forwarding (S3)"
bash /opt/yoe/deploy/common/compliance.sh

log "host firewall"
bash /opt/yoe/deploy/common/firewall.sh "$ROLE"

log "role: $ROLE"
bash "/opt/yoe/deploy/$ROLE/install.sh"

echo "ok" > "$STATE/provision.status"
date -u +%FT%TZ > "$STATE/provisioned_at"
log "done"
