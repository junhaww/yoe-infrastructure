#!/usr/bin/env bash
# S1 후속: 멈췄던 VM 이 다시 켜진 뒤 이중화가 회복되는 시간을 잰다.
#   옛 primary 는 pg-node.sh 가 상대 primary 를 보고 스스로 데이터를 치운 뒤 standby 로 합류한다(펜싱).
#   사용법: scenarios/s1-node-failure/recover.sh <run.sh 가 출력한 RUN_DIR>
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
RUN_DIR="${1:?RUN_DIR}"; export TIMELINE="$RUN_DIR/timeline.csv"

mark human vm_start_requested "console Start: app-1 + old primary"
for h in $APP_NODES $DATA_NODES; do
  wait_ssh "$h" 900 && mark auto "ssh_back:$h" ""
done
until [ "$(db_counts)" = "1 2 2" ]; do sleep 2; done
mark auto redundancy_restored "primary=$(db_primary) standby=2 sync=2"
until curl -fsSk -m 2 "$BASE_URL/healthz" >/dev/null; do sleep 1; done
mark auto lb_ok ""

for n in $DATA_NODES; do
  rsh "$n" "sudo docker logs yoe-data-postgres-1 2>&1 | grep '\[pg-node\]' | tail -n 8" > "$RUN_DIR/pg-node-$n.log" || true
done
collect_ops_logs "$RUN_DIR"
py scenarios/lib/summarize.py "$(rel "$RUN_DIR")" >/dev/null
echo "펜싱 기록: $RUN_DIR/pg-node-*.log"
cat "$RUN_DIR"/pg-node-*.log
