#!/usr/bin/env bash
# 수동 승격 (runbook): WAL 위치가 가장 앞선 살아 있는 standby 를 primary 로 올리고,
# 남은 standby 가 새 primary 를 따르도록 primary_conninfo 를 바꾼다 (동기 복제 회복 = 결제 재개 조건).
set -Eeuo pipefail
. "$(dirname "$0")/../lib/common.sh"

best=""; best_lsn=-1
for n in $DATA_NODES; do
  r=$(pg_admin "$n" <<< "select case when pg_is_in_recovery() then pg_wal_lsn_diff(pg_last_wal_replay_lsn(),'0/0')::bigint else -1 end;" 2>/dev/null || echo "")
  [ -n "$r" ] && [ "$r" -ge 0 ] && [ "$r" -gt "$best_lsn" ] && { best=$n; best_lsn=$r; }
done
[ -n "$best" ] || { echo "[promote] 승격할 standby 가 없다" >&2; exit 1; }
echo "[promote] $best 승격 (replay lsn $best_lsn)"
pg_admin "$best" <<< "select pg_promote(true, 30);"
NEW_IP=$(rsh "$best" "sudo grep ^NODE_IP /etc/yoe/node.env | cut -d= -f2")   # node.env 는 root 600
[ -n "$NEW_IP" ] || { echo "[promote] 새 primary IP 를 읽지 못했다" >&2; exit 1; }
for n in $DATA_NODES; do
  [ "$n" = "$best" ] && continue
  if [ "$(pg_admin "$n" <<< "select pg_is_in_recovery();" 2>/dev/null)" = "t" ]; then
    echo "[promote] $n 의 upstream 을 $NEW_IP 로 변경"
    pg_admin "$n" <<SQL
select format('alter system set primary_conninfo = %L',
              regexp_replace(current_setting('primary_conninfo'), 'host=[0-9.]*', 'host=$NEW_IP')) \\gexec
select pg_reload_conf();
SQL
  fi
done
