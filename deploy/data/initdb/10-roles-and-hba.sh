#!/usr/bin/env bash
# 최초 initdb 때 한 번만 실행된다 (docker-entrypoint-initdb.d). standby 는 복제로 그대로 받는다.
set -Eeuo pipefail
# 초기화 중에는 standby 가 아직 없다. 동기 복제 대기에 걸리지 않도록 이 세션들만 로컬 커밋으로 둔다.
export PGOPTIONS="-c synchronous_commit=local"

psql -v ON_ERROR_STOP=1 --username postgres --dbname postgres <<SQL
-- 복제 전용 계정
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '${REPLICATION_PASSWORD}';
-- 테이블 소유자 (로그인 불가). 앱 계정이 소유자가 아니어야 트리거·제약을 끌 수 없다
CREATE ROLE yoe_owner NOLOGIN;
-- 앱 계정
CREATE ROLE yoe WITH LOGIN PASSWORD '${DB_APP_PASSWORD}';
-- 앱의 일반 쓰기(장바구니, 주문 생성, 접근 기록)는 로컬 커밋. 확정 결제 기록 트랜잭션만
-- SET LOCAL synchronous_commit = on 으로 동기 standby 확인을 기다린다 (payments.py)
ALTER ROLE yoe SET synchronous_commit = 'local';
CREATE DATABASE yoe OWNER yoe_owner;
REVOKE ALL ON DATABASE yoe FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE yoe TO yoe;
-- 운영 감시 계정: 지표 조회, 백업(읽기), 승격, standby 재지정만. 슈퍼유저가 아니다.
CREATE ROLE opsmon WITH LOGIN PASSWORD '${DB_MONITOR_PASSWORD}';
GRANT pg_monitor, pg_read_all_data TO opsmon;
GRANT CONNECT ON DATABASE yoe TO opsmon;
GRANT EXECUTE ON FUNCTION pg_promote(boolean, integer) TO opsmon;
GRANT EXECUTE ON FUNCTION pg_reload_conf() TO opsmon;
GRANT ALTER SYSTEM ON PARAMETER primary_conninfo TO opsmon;
SQL

psql -v ON_ERROR_STOP=1 --username postgres --dbname yoe <<SQL
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CREATE, USAGE ON SCHEMA public TO yoe_owner;
SQL
psql -v ON_ERROR_STOP=1 --username postgres --dbname yoe -f /docker-entrypoint-initdb.d/20-schema.sql.in
psql -v ON_ERROR_STOP=1 --username postgres --dbname yoe -f /docker-entrypoint-initdb.d/30-seed.sql.in

# 접속 허용 규칙을 최소로 다시 쓴다. 네트워크 접속은 TLS(hostssl) 만 허용한다.
cat > "$PGDATA/pg_hba.conf" <<HBA
# TYPE     DATABASE     USER        ADDRESS           METHOD
local      all          all                           trust
host       all          all         127.0.0.1/32      scram-sha-256
hostnossl  all          all         0.0.0.0/0         reject
hostssl    replication  replicator  ${NETWORK_CIDR}   scram-sha-256
hostssl    yoe          yoe         ${NETWORK_CIDR}   scram-sha-256
hostssl    all          opsmon      ${NETWORK_CIDR}   scram-sha-256
host       all          all         0.0.0.0/0         reject
HBA
