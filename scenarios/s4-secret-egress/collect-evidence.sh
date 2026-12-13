#!/usr/bin/env bash
# 침해 대응의 첫 단계: 격리 전에 휘발성 증거를 남긴다 (연결, 프로세스, 로그, 방화벽 상태)
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
RUN_DIR="${1:?}"; T="${2:-app-2}"
E="$RUN_DIR/evidence-$T"; mkdir -p "$E"
rsh "$T" "sudo ss -tnp state established" > "$E/ss-established.txt" || true
rsh "$T" "ps -eo pid,ppid,user,lstart,cmd --sort=start_time | tail -n 25" > "$E/ps.txt" || true
rsh "$T" "sudo systemctl status yoe-sim-exfil --no-pager 2>&1 | head -n 20" > "$E/unit-status.txt" || true
rsh "$T" "sudo journalctl -u yoe-sim-exfil --no-pager -n 50" > "$E/unit-journal.txt" || true
rsh "$T" "sudo journalctl -k --no-pager --since '-15min' | grep 'UFW BLOCK' | tail -n 50" > "$E/ufw-block.txt" || true
rsh "$T" "sudo ufw status numbered" > "$E/ufw-status.txt" || true
rsh "$T" "cat /var/lib/prometheus/node-exporter/egress.prom" > "$E/egress-metrics.txt" || true
rsh "$T" "sudo sha256sum /opt/yoe-sim/* 2>/dev/null" > "$E/sim-files.sha256" || true
echo "[evidence] $E"
