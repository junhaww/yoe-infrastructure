#!/usr/bin/env bash
# 측정·시나리오 스크립트 공통 함수. 본인 PC(VPN 연결 상태)에서 실행한다.
# Git Bash(Windows), WSL, macOS, Linux 에서 동작하도록 bash + ssh + curl + docker 만 가정한다.
# 필요 파일 (terraform apply 뒤 한 번 만든다):
#   terraform output -raw ssh_config > ops/ssh_config
#   terraform output -raw lab_env    > ops/lab.env
set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export MSYS_NO_PATHCONV=1   # Git Bash 가 /work 같은 경로를 C:/... 로 바꾸지 않게
export K6_NO_USAGE_REPORT=true

[ -f "$REPO/ops/lab.env" ] || { echo "ops/lab.env 가 없다. README 의 '측정 준비'를 먼저 한다." >&2; exit 1; }
[ -f "$REPO/ops/ssh_config" ] || { echo "ops/ssh_config 가 없다." >&2; exit 1; }
# shellcheck disable=SC1091
. "$REPO/ops/lab.env"
export BASE_URL="https://${SERVICE_IP}"

SSH=(ssh -F "$REPO/ops/ssh_config" -o BatchMode=yes -o LogLevel=ERROR)
rsh() { "${SSH[@]}" "$@"; }

# root 소유 원격 파일을 PC 로 가져온다. 'ssh sudo cat > 파일' 은 수 MB 이상에서 끝이 잘릴 수 있어
# (Git Bash ssh 의 stdout 종료 경합) 임시 사본을 만들어 scp 로 받는다.
fetch_root_file() { # <host> <remote_path> <local_path>
  local h=$1 src=$2 dst=$3 tmp="/tmp/yoe-fetch-$$-$RANDOM"
  rsh "$h" "sudo install -m 600 -o \$(id -un) '$src' '$tmp'"
  scp -F "$REPO/ops/ssh_config" -o BatchMode=yes -o LogLevel=ERROR -q "$h:$tmp" "$dst"
  rsh "$h" "rm -f '$tmp'"
}

now_utc() { date -u +%FT%T.%3NZ; }
epoch() { date -u +%s; }

# ---------------------------------------------------------------------------
# 실행 디렉터리와 타임라인
# ---------------------------------------------------------------------------
new_run() { # <scenario-dir> <label>
  RUN_DIR="$1/runs/$(date -u +%Y%m%dT%H%M%SZ)-$2"
  mkdir -p "$RUN_DIR"
  TIMELINE="$RUN_DIR/timeline.csv"
  echo "ts_utc,actor,event,detail" > "$TIMELINE"
  echo "결과 디렉터리: $RUN_DIR"
}

mark() { # <actor:auto|human|system> <event> [detail]
  local ts; ts=$(now_utc)
  printf '%s,%s,%s,"%s"\n' "$ts" "$1" "$2" "${3:-}" >> "$TIMELINE"
  printf '\033[1;36m[%s] %-6s %s\033[0m %s\n' "$ts" "$1" "$2" "${3:-}"
  export LAST_MARK_TS="$ts"
}

# ---------------------------------------------------------------------------
# 도구 래퍼: 로컬에 없으면 docker 이미지로 실행
# ---------------------------------------------------------------------------
host_path() { (cd "$1" && (pwd -W 2>/dev/null || pwd)); }

py() {
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys' >/dev/null 2>&1; then
    (cd "$REPO" && python3 "$@")
  else
    docker run --rm -i -v "$(host_path "$REPO")":/repo -w /repo python:3.12-slim python "$@"
  fi
}

# 경로 인자를 저장소 기준 상대 경로로 바꿔 준다 (docker 실행 대비)
rel() { local p; p="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; echo "${p#"$REPO"/}"; }

k6_run() { # <out-dir> [k6 run 인자...]  - csv 와 요약을 out-dir 에 남긴다
  local out="$1"; shift
  mkdir -p "$out"
  if command -v k6 >/dev/null 2>&1; then
    (cd "$REPO" && K6_CSV_TIME_FORMAT=unix_milli k6 run -q --out "csv=$(rel "$out")/k6.csv" \
      --console-output "$(rel "$out")/console.log" -e OUT_DIR="$(rel "$out")" "$@" tests/k6/load.js) | tee "$out/k6-stdout.txt"
  else
    docker run --rm -i -v "$(host_path "$REPO")":/work -w /work -e K6_NO_USAGE_REPORT=true \
      -e K6_CSV_TIME_FORMAT=unix_milli grafana/k6:0.54.0 run -q --out "csv=$(rel "$out")/k6.csv" \
      --console-output "$(rel "$out")/console.log" -e OUT_DIR="$(rel "$out")" "$@" tests/k6/load.js | tee "$out/k6-stdout.txt"
  fi
}

# ---------------------------------------------------------------------------
# 상태 조회
# ---------------------------------------------------------------------------
watchdog_metrics() { rsh mon "curl -s -m 3 http://127.0.0.1:9101/metrics" 2>/dev/null || true; }

db_primary() { # 현재 primary 노드 이름 (data-1|data-2|빈 값)
  watchdog_metrics | awk -F'[{}"= ]+' '/^yoe_pg_is_primary/ && $NF==1 {print $3}' | head -n1
}

db_counts() { # primary_count standby_count sync_standby_count
  watchdog_metrics | awk '/^yoe_pg_primary_count/{p=$2} /^yoe_pg_standby_count/{s=$2} /^yoe_pg_sync_standby_count/{y=$2} END{print p+0, s+0, y+0}'
}

pg_admin() { # <node> : 그 노드의 DB 에 관리자 psql (표준입력으로 SQL)
  rsh "$1" "sudo docker exec -i yoe-data-postgres-1 psql -q -tAX -U postgres -d yoe -v ON_ERROR_STOP=1"
}

wait_ssh() { # <host> [timeout_s]
  local h=$1 t=${2:-600} start; start=$(epoch)
  until rsh "$h" true 2>/dev/null; do
    [ $(( $(epoch) - start )) -ge "$t" ] && return 1
    sleep 3
  done
}

collect_ops_logs() { # <run-dir> : 감시기·경보 기록을 가져온다
  rsh mon "sudo cat /var/log/yoe/failover.jsonl 2>/dev/null" > "$1/failover.jsonl" || true
  rsh mon "sudo cat /var/log/yoe/alerts.jsonl 2>/dev/null" > "$1/alerts.jsonl" || true
}

prom_snapshot() { # <run-dir> <start_iso> <end_iso>
  py measure/prom_snapshot.py --prom "$PROM_URL" --start "$2" --end "$3" --out "$(rel "$1")"
}

inject_poweroff() { # <host> : 전원 차단처럼 즉시 정지 (sync 없이 sysrq poweroff)
  rsh "$1" "sudo sh -c 'echo 1 > /proc/sys/kernel/sysrq; nohup sh -c \"sleep 1; echo o > /proc/sysrq-trigger\" >/dev/null 2>&1 &'" || true
}
