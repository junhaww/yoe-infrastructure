#!/usr/bin/env bash
# 부하 테스트 1회 실행 + 같은 구간의 서버 지표 수집
#   사용법: measure/load-test.sh <label> <profile> [k6 -e 인자...]
#   예)   measure/load-test.sh L1-nocache ramp -e MAX_RPS=200 -e STEPS=5
#         measure/load-test.sh L3-sale sale -e RATE=150 -e DURATION=60s
# 결과: evidence/load/<UTC>-<label>/ (k6.csv, brief.json, analysis.md, prom_snapshot.md, config.txt)
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"

LABEL="${1:?label}"; PROFILE="${2:?profile}"; shift 2
OUT="$REPO/evidence/load/$(date -u +%Y%m%dT%H%M%SZ)-$LABEL"
mkdir -p "$OUT"

# 현재 앱 설정을 함께 남긴다 (캐시 on/off, 게이트, 대수) - 전후 비교의 조건 기록
{
  echo "label=$LABEL profile=$PROFILE args=$*"
  echo "base_url=$BASE_URL app_nodes=$APP_NODES"
  rsh mon "curl -s http://127.0.0.1:9090/api/v1/query?query=yoe_app_info" | \
    py -c 'import sys,json; [print(r["metric"]) for r in json.load(sys.stdin)["data"]["result"]]' || true
} > "$OUT/config.txt"

echo "[load] 재고·장바구니·캐시 원복"
"$REPO/measure/reset-data.sh"

START=$(now_utc)
k6_run "$OUT" -e BASE_URL="$BASE_URL" -e PROFILE="$PROFILE" -e RUN_ID="$LABEL-$(epoch)" "$@" || true
END=$(now_utc)
sleep 10   # 마지막 scrape 를 기다린다

py measure/analyze_k6.py "$(rel "$OUT/k6.csv")" --out "$(rel "$OUT")" >/dev/null
prom_snapshot "$OUT" "$START" "$END" >/dev/null || echo "[load] Prometheus 조회 실패 (VPN/포트 확인)"
gzip -f "$OUT/k6.csv"
echo "[load] 결제 정확성 검증 (30초 뒤)"
"$REPO/measure/verify-payments.sh" "$OUT" "$OUT/console.log" || true

echo; echo "== 요약 ($OUT)"; cat "$OUT/brief.json"; echo; cat "$OUT/prom_snapshot.md" 2>/dev/null || true
cat "$OUT/payment_verification.md" 2>/dev/null || true
