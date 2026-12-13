#!/usr/bin/env bash
# SLI/SLO 달성 여부: 지정 구간(기본 최근 24시간)의 가용성·지연 SLI 를 Prometheus 에서 계산
#   사용법: measure/slo-report.sh [구간, 예: 24h | 6h | 30m]
set -Eeuo pipefail
. "$(dirname "$0")/../scenarios/lib/common.sh"
W="${1:-24h}"
OUT="$REPO/evidence/slo"; mkdir -p "$OUT"
F="$OUT/slo-$(date -u +%Y%m%dT%H%M%SZ)-$W.md"

q() { curl -s --get "$PROM_URL/api/v1/query" --data-urlencode "query=$1" | \
      py -c 'import sys,json; r=json.load(sys.stdin)["data"]["result"]; print(r[0]["value"][1] if r else "NaN")'; }

TOTAL=$(q "sum(increase(yoe_http_requests_total{route=~\"/api/.*\"}[$W]))")
BAD=$(q "sum(increase(yoe_http_requests_total{route=~\"/api/.*\",status=~\"5..\"}[$W])) or vector(0)")
READ_FAST=$(q "sum(increase(yoe_http_request_duration_seconds_bucket{method=\"GET\",route=~\"/api/products.*\",le=\"0.3\"}[$W])) / sum(increase(yoe_http_request_duration_seconds_count{method=\"GET\",route=~\"/api/products.*\"}[$W]))")
RES_FAST=$(q "sum(increase(yoe_http_request_duration_seconds_bucket{route=\"/api/orders/{oid}/pay\",le=\"1.0\"}[$W])) / sum(increase(yoe_http_request_duration_seconds_count{route=\"/api/orders/{oid}/pay\"}[$W]))")
PAY_TOTAL=$(q "sum(increase(yoe_http_requests_total{route=\"/api/orders/{oid}/pay\"}[$W]))")
PAY_BAD=$(q "sum(increase(yoe_http_requests_total{route=\"/api/orders/{oid}/pay\",status=~\"5..\"}[$W])) or vector(0)")
UPTIME=$(q "avg_over_time((max(yoe_pg_primary_count) >= bool 1)[$W:15s])")

py - "$W" "$TOTAL" "$BAD" "$READ_FAST" "$RES_FAST" "$UPTIME" "$PAY_TOTAL" "$PAY_BAD" > "$F" <<'PY'
import sys
w, total, bad, rf, wf, up, pt, pb = sys.argv[1:9]
f = lambda x: float(x) if x not in ("NaN", "") else float("nan")
total, bad, rf, wf, up, pt, pb = map(f, (total, bad, rf, wf, up, pt, pb))
pay_ok = 1 - pb / pt if pt else float("nan")
avail = 1 - bad / total if total else float("nan")
budget = 0.001 * total
rows = [
    ("가용성 (5xx 아닌 /api 요청 비율)", "≥ 99.9%", f"{avail*100:.3f}%", avail >= 0.999),
    ("결제 API 성공률 (5xx 아님, 402 거절은 정상)", "≥ 99.9%", f"{pay_ok*100:.3f}%", pay_ok >= 0.999),
    ("조회 응답 300ms 이내 비율", "≥ 95%", f"{rf*100:.2f}%", rf >= 0.95),
    ("결제 응답 1s 이내 비율", "≥ 95%", f"{wf*100:.2f}%", wf >= 0.95),
    ("쓰기 가능한 DB 존재 시간 비율", "≥ 99.9%", f"{up*100:.3f}%", up >= 0.999),
]
print(f"구간: 최근 {w} · 전체 요청 {total:.0f} · 5xx {bad:.0f} · 오류 예산(0.1%) {budget:.0f}건 중 {bad:.0f}건 사용\n")
print("| SLI | SLO | 실측 | 달성 |\n|---|---|---|---|")
for name, slo, val, ok in rows:
    print(f"| {name} | {slo} | {val} | {'달성' if ok else '미달'} |")
PY
cat "$F"
