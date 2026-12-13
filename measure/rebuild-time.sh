#!/usr/bin/env bash
# 재현성 측정: terraform destroy → apply → 서비스 응답까지 걸린 시간
#   ③ 구축·재현성 "destroy 후 재생성" 증빙 + 전체 재구축 RTO 근거
# 주의: 모든 자원을 지웠다가 다시 만든다. DB 데이터도 초기 상태로 돌아간다.
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TF="${TF:-terraform}"
OUT="$REPO/evidence/rebuild/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
cd "$REPO/terraform"

$TF state list > "$OUT/state-before.txt"
$TF output -json nodes > "$OUT/nodes-before.json"

t0=$(date +%s)
$TF destroy -auto-approve -no-color > "$OUT/destroy.log" 2>&1
t1=$(date +%s)
test -z "$($TF state list)" && echo "state empty after destroy" | tee -a "$OUT/summary.txt"

$TF apply -auto-approve -no-color > "$OUT/apply.log" 2>&1
t2=$(date +%s)
$TF output -raw ssh_config > "$REPO/ops/ssh_config"
$TF output -raw lab_env > "$REPO/ops/lab.env"
. "$REPO/ops/lab.env"

until curl -fsSk -m 3 "https://$SERVICE_IP/api/products" >/dev/null 2>&1; do sleep 2; done
t3=$(date +%s)

$TF state list > "$OUT/state-after.txt"
diff "$OUT/state-before.txt" "$OUT/state-after.txt" > "$OUT/state-diff.txt" && echo "state address list identical" >> "$OUT/summary.txt"
$TF plan -detailed-exitcode -no-color > "$OUT/plan-after.txt" 2>&1 && echo "plan after apply: No changes" >> "$OUT/summary.txt" || true

cat >> "$OUT/summary.txt" <<EOF
destroy_seconds=$((t1 - t0))
apply_seconds=$((t2 - t1))            # VM 생성 + 네트워크 규칙 + 서버 안 구성(provisioner) 포함
service_ready_after_apply_seconds=$((t3 - t2))
total_rebuild_seconds=$((t3 - t1))     # 빈 상태에서 서비스 응답까지 = 전체 재구축 RTO
EOF
cat "$OUT/summary.txt"
