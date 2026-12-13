#!/usr/bin/env bash
# 유출 경로 1 재현: 가짜 키를 담은 파일을 '임시 저장소'에 커밋하고 gitleaks 가 잡는지 본다.
# 본 저장소에는 절대 커밋하지 않는다 (scenarios/*/runs/ 아래 임시 git 저장소를 만든다).
set -Eeuo pipefail
RUN_DIR="${1:?}"; KEY="${2:?}"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SANDBOX="$RUN_DIR/leak-sandbox"
rm -rf "$SANDBOX"; mkdir -p "$SANDBOX"
(
  cd "$SANDBOX"
  git init -q
  git config user.email sim@example.invalid; git config user.name sim
  printf 'PG_URL=https://pg.example.invalid\nYOE_PG_API_KEY=%s\n' "$KEY" > payment.env
  git add payment.env; git commit -qm "add payment config (simulated mistake)"
)
cfg="$REPO/.gitleaks.toml"
if command -v gitleaks >/dev/null 2>&1; then
  rc=0
  gitleaks git "$SANDBOX" --config "$cfg" --redact --no-banner -r "$RUN_DIR/gitleaks-report.json" > "$RUN_DIR/gitleaks.txt" 2>&1 || rc=$?
else
  rc=0
  MSYS_NO_PATHCONV=1 docker run --rm -v "$(cd "$REPO" && (pwd -W 2>/dev/null || pwd))":/repo zricethezav/gitleaks:v8.21.2 \
    git "/repo/${SANDBOX#"$REPO"/}" --config /repo/.gitleaks.toml --redact --no-banner \
    -r "/repo/${RUN_DIR#"$REPO"/}/gitleaks-report.json" > "$RUN_DIR/gitleaks.txt" 2>&1 || rc=$?
fi
rm -rf "$SANDBOX"
if [ "$rc" -ne 0 ]; then echo "[leak-check] gitleaks DETECTED the committed key (exit $rc)"; else echo "[leak-check] gitleaks found nothing"; fi
printf '%s,system,leak_commit_check,"gitleaks exit=%s"\n' "$(date -u +%FT%T.%3NZ)" "$rc" >> "$RUN_DIR/timeline.csv"
