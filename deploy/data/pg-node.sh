#!/usr/bin/env bash
# PostgreSQL 노드 시작 스크립트 (컨테이너 entrypoint). DB 3대가 같은 스크립트를 쓴다.
# 시작할 때 나머지 노드(PEER_IPS) 중 primary 를 찾아 자기 역할을 정한다.
#
#   다른 노드가 primary        → 나는 standby. 이미 그 primary 를 따르는 standby 면 그대로,
#                                아니면(예: 장애 뒤 돌아온 옛 primary) 내 데이터를 치우고 다시 복제 (펜싱)
#   primary 가 없음            → 내 데이터 그대로 시작 (standby.signal 이 있으면 standby, 없으면 primary)
#   내 데이터가 없음            → INITIAL_ROLE=primary 면 initdb, 아니면 primary 가 생길 때까지 기다렸다가 복제
set -Eeuo pipefail

PGDATA="${PGDATA:-/var/lib/postgresql/data/pgdata}"
PGROOT="$(dirname "$PGDATA")"
export PGCONNECT_TIMEOUT=3 PGSSLMODE=require

log() { echo "[pg-node] $(date -u +%FT%TZ) $*"; }

probe() { # <ip> → t(standby) | f(primary) | 빈 값
  PGPASSWORD="$DB_MONITOR_PASSWORD" psql -h "$1" -U opsmon -d postgres -tAX \
    -c 'select pg_is_in_recovery()' 2>/dev/null || true
}

find_primary() {
  local ip
  IFS=',' read -r -a peers <<< "$PEER_IPS"
  for ip in "${peers[@]}"; do
    if [ "$(probe "$ip")" = "f" ]; then echo "$ip"; return 0; fi
  done
  return 0
}

clone_from() { # <primary ip>
  if [ -s "$PGDATA/PG_VERSION" ]; then
    local aside
    aside="$PGROOT/pgdata.fenced-$(date -u +%Y%m%dT%H%M%SZ)"
    log "moving old data aside: $aside"
    mv "$PGDATA" "$aside"
    # 치운 데이터는 최근 2개만 남긴다 (디스크 20GB)
    find "$PGROOT" -maxdepth 1 -name 'pgdata.fenced-*' -printf '%T@ %p\n' | sort -rn | tail -n +3 | cut -d' ' -f2- | xargs -r rm -rf
  fi
  mkdir -p "$PGDATA"
  chown postgres:postgres "$PGDATA"
  chmod 700 "$PGDATA"
  log "pg_basebackup from $1"
  gosu postgres pg_basebackup \
    -d "host=$1 port=5432 user=replicator password=$REPLICATION_PASSWORD application_name=$NODE_NAME sslmode=require" \
    -D "$PGDATA" -R -X stream -c fast
  log "clone complete (standby of $1)"
}

mkdir -p "$PGROOT"
chown postgres:postgres "$PGROOT"

primary="$(find_primary)"
log "node=$NODE_NAME initial_role=$INITIAL_ROLE peers=$PEER_IPS primary_found='${primary}'"

if [ -n "$primary" ]; then
  if [ -f "$PGDATA/standby.signal" ] && grep -q "host=$primary " "$PGDATA/postgresql.auto.conf" 2>/dev/null; then
    log "already a standby of $primary"
  else
    log "another node ($primary) is primary -> fence myself and rejoin as its standby"
    clone_from "$primary"
  fi
elif [ ! -s "$PGDATA/PG_VERSION" ]; then
  if [ "$INITIAL_ROLE" = "primary" ]; then
    log "no data, initial primary -> initdb (docker-entrypoint)"
  else
    log "no data, waiting for a primary among $PEER_IPS"
    until primary="$(find_primary)"; [ -n "$primary" ]; do sleep 5; done
    clone_from "$primary"
  fi
else
  if [ -f "$PGDATA/standby.signal" ]; then
    log "starting with existing data as standby (no primary reachable)"
  else
    log "starting with existing data as primary (no other primary reachable)"
  fi
fi

exec docker-entrypoint.sh "$@"
