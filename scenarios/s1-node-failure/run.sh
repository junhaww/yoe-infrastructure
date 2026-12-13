#!/usr/bin/env bash
# S1 장애: "새벽에 서버 일부가 멈춰 서비스가 흔들린다" — 세일 중 결제가 들어오는 상황
#   app-1 과 DB primary 가 있는 VM 을 동시에 전원 차단(sysrq poweroff)한다. 같은 랙의 전원 장애를 모사.
#   끝나면 결제 정확성(확정 결제 손실 0, 중복 결제 0, 원장 무결성)을 자동으로 검증한다.
#
#   사용법: scenarios/s1-node-failure/run.sh before   # auto_failover = false 상태에서 (사람이 승격)
#           scenarios/s1-node-failure/run.sh after    # auto_failover = true 로 apply 한 뒤
#   환경변수: RATE(기본 30 RPS, 구매 40%), DURATION(기본 4m), BASELINE(주입 전 대기, 기본 60s)
#
# 진행 중 화면 안내를 따른다. before 모드에서는 경보를 확인한 뒤 Enter 를 눌러 수동 승격한다.
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"
MODE="${1:?before|after}"
RATE="${RATE:-30}"; DURATION="${DURATION:-4m}"; BASELINE="${BASELINE:-60}"
HERE="$REPO/scenarios/s1-node-failure"
new_run "$HERE" "$MODE"

# --- 사전 점검 ------------------------------------------------------------
read -r PC SC YC <<< "$(db_counts)"
AUTO=$(watchdog_metrics | awk '/^yoe_watchdog_auto_failover/{print $2}')
P=$(db_primary)
[ "$PC" = 1 ] && [ "$SC" = 2 ] || { echo "DB 가 primary 1 + standby 2 상태가 아니다 ($PC/$SC). recover.sh 먼저." >&2; exit 1; }
for h in $APP_NODES $DATA_NODES mon; do rsh "$h" true || { echo "$h 접속 불가" >&2; exit 1; }; done
if [ "$MODE" = before ] && [ "$AUTO" != 0 ]; then echo "before 는 auto_failover=false 상태에서 한다" >&2; exit 1; fi
if [ "$MODE" = after ] && [ "$AUTO" != 1 ]; then echo "after 는 auto_failover=true 로 apply 한 뒤 한다" >&2; exit 1; fi
mark system precheck "mode=$MODE primary=$P auto_failover=$AUTO rate=$RATE duration=$DURATION"
"$REPO/measure/reset-data.sh" >/dev/null

# --- 부하 시작 ------------------------------------------------------------
LOAD_START=$(now_utc)
k6_run "$RUN_DIR/k6" -e BASE_URL="$BASE_URL" -e PROFILE=steady -e RATE="$RATE" -e DURATION="$DURATION" \
  -e PURCHASE_RATIO=0.4 -e USERS=60 > "$RUN_DIR/k6.log" 2>&1 &
K6PID=$!
mark system load_start "steady ${RATE} RPS (purchase 40%) for ${DURATION}"
sleep "$BASELINE"

# --- 장애 주입 ------------------------------------------------------------
mark system inject "poweroff app-1 + $P (DB primary)"
INJECT_TS="$LAST_MARK_TS"
inject_poweroff app-1
inject_poweroff "$P"

# --- 관찰 / 대응 -----------------------------------------------------------
lost=false; restored=false; acked=false
while kill -0 "$K6PID" 2>/dev/null; do
  read -r PC SC YC <<< "$(db_counts)"
  if ! $lost && [ "$PC" = 0 ]; then lost=true; mark auto db_primary_lost "primary_count=0 standby_count=$SC"; fi
  if $lost && ! $restored && [ "$PC" = 1 ]; then restored=true; mark auto db_primary_restored "new primary=$(db_primary)"; fi
  if $restored && [ -z "${sync_back:-}" ] && [ "$YC" -ge 1 ]; then sync_back=1; mark auto payments_resumed "sync standbys=$YC (결제 재개 조건)"; fi
  if [ "$MODE" = before ] && $lost && ! $restored && ! $acked; then
    echo
    echo ">>> 운영자 역할: Grafana(http://$ADMIN_IP:3000) 또는 Alertmanager(http://$ADMIN_IP:9093) 에서"
    echo ">>> PostgresPrimaryMissing 경보를 '확인'한 순간 Enter 를 누른다 (수동 승격 실행)."
    read -r _
    acked=true; mark human ack_alert "operator acknowledged PostgresPrimaryMissing"
    "$HERE/manual-promote.sh" | tee -a "$RUN_DIR/manual-promote.log"
    mark human promote_done "manual promote + repoint remaining standby"
  fi
  sleep 2
done
wait "$K6PID" || true
mark system load_end ""

# --- 수집과 분석 -----------------------------------------------------------
sleep 10
collect_ops_logs "$RUN_DIR"
py measure/analyze_k6.py "$(rel "$RUN_DIR/k6/k6.csv")" --inject "$INJECT_TS" --out "$(rel "$RUN_DIR/k6")" >/dev/null
prom_snapshot "$RUN_DIR" "$LOAD_START" "$(now_utc)" >/dev/null || true
gzip -f "$RUN_DIR/k6/k6.csv"
echo "[s1] 결제 정확성 검증 (대사 작업을 30초 기다린 뒤)"
"$REPO/measure/verify-payments.sh" "$RUN_DIR" "$RUN_DIR/k6/console.log" || true
py scenarios/lib/summarize.py "$(rel "$RUN_DIR")"

cat <<EOF

다음 단계 (이중화 회복):
  1) Solid Cloud 콘솔 > Compute > Instances 에서 멈춘 VM 2대(app-1, $P)를 Start 한다.
  2) 시작 버튼을 누른 직후 실행:  scenarios/s1-node-failure/recover.sh "$RUN_DIR"
EOF
