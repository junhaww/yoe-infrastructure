# 실행 요약: 20261213T123212Z-after

## 타임라인 (T+ 는 장애 주입 기준 초)

| 시각 (UTC) | T+ (s) | 주체 | 사건 | 내용 |
|---|---|---|---|---|
| 12:32:20.116 | -61.7 | system | precheck | mode=after primary=data-2 auto_failover=1 rate=30 duration=4m |
| 12:32:21.741 | -60.1 | system | load_start | steady 30 RPS (purchase 40%) for 4m |
| 12:33:21.865 | +0.0 | system | inject | poweroff app-1 + data-2 (DB primary) |
| 12:33:28.349 | +6.5 | user | user:first_error | k6 첫 실패 요청 |
| 12:33:30.149 | +8.3 | auto | db_primary_lost | primary_count=0 standby_count=2 |
| 12:33:30.963 | +9.1 | auto | watchdog:roles_changed | {"auto": true, "roles": {"data-1": "standby", "data-2": null, "data-3": "standby"}, "sync_standbys": 0} |
| 12:33:36.617 | +14.8 | auto | alert:firing:PostgresPrimaryMissing | 쓰기 가능한 DB(primary)가 없음 - 예약 불가 |
| 12:33:38.277 | +16.4 | user | user:last_error | k6 마지막 실패 요청 |
| 12:33:39.060 | +17.2 | auto | watchdog:failover_start | {"auto": true, "candidate": "data-1", "missing_checks": 3, "lsn": {"data-1": 307835312, "data-3": 307835312}} |
| 12:33:39.378 | +17.5 | auto | watchdog:failover_done | {"auto": true, "promoted": "data-1"} |
| 12:33:39.421 | +17.6 | auto | watchdog:repoint_done | {"auto": true, "node": "data-3", "upstream": "172.29.9.21"} |
| 12:33:41.615 | +19.8 | auto | alert:firing:AppInstanceDown | API 인스턴스 https://172.29.9.11:8443/healthz 중단 |
| 12:33:43.090 | +21.2 | auto | db_primary_restored | new primary=data-1 |
| 12:33:43.116 | +21.3 | auto | payments_resumed | sync standbys=1 (결제 재개 조건) |
| 12:33:43.469 | +21.6 | auto | watchdog:roles_changed | {"auto": true, "roles": {"data-1": "primary", "data-2": null, "data-3": "standby"}, "sync_standbys": 1} |
| 12:33:46.616 | +24.8 | auto | alert:firing:NodeDown | 노드 172.29.9.22 응답 없음 |
| 12:33:46.616 | +24.8 | auto | alert:firing:NodeDown | 노드 172.29.9.11 응답 없음 |
| 12:33:46.618 | +24.8 | auto | alert:resolved:PostgresPrimaryMissing | 쓰기 가능한 DB(primary)가 없음 - 예약 불가 |
| 12:34:46.616 | +84.8 | auto | alert:firing:PostgresOneSyncStandbyLeft | 동기 standby 1대만 남음 - 1대 더 잃으면 결제 중단 |
| 12:34:51.618 | +89.8 | auto | alert:resolved:ErrorBudgetFastBurn | 오류 예산 급속 소진 |
| 12:36:29.409 | +187.5 | system | load_end |  |
| 12:37:24.188 | +242.3 | human | vm_start_requested | console Start: app-1 + old primary |
| 12:40:43.379 | +441.5 | auto | ssh_back:app-1 |  |
| 12:40:44.554 | +442.7 | auto | ssh_back:app-2 |  |
| 12:40:45.470 | +443.6 | auto | ssh_back:data-1 |  |
| 12:40:46.535 | +444.7 | auto | ssh_back:data-2 |  |
| 12:40:46.648 | +444.8 | auto | alert:resolved:NodeDown | 노드 172.29.9.22 응답 없음 |
| 12:40:46.767 | +444.9 | auto | watchdog:roles_changed | {"auto": true, "roles": {"data-1": "primary", "data-2": "standby", "data-3": "standby"}, "sync_standbys": 2} |
| 12:40:47.444 | +445.6 | auto | ssh_back:data-3 |  |
| 12:40:49.058 | +447.2 | auto | redundancy_restored | primary=data-1 standby=2 sync=2 |
| 12:40:49.823 | +448.0 | auto | lb_ok |  |

## 핵심 수치

| 지표 | 값 |
|---|---|
| 탐지까지 (주입 → 첫 경보/감시기 인지) | 9.1 s |
| DB 승격 완료까지 | 17.5 s |
| 쓰기 가능한 DB 복구까지 | 21.2 s |
| 사용자 영향 시간 (주입 → 마지막 실패 요청) | 16.41 s |
| 오류 구간 길이 (첫 실패 → 마지막 실패) | 9.93 s |
| 실패 요청 / 전체 | 128 / 9946 |
| 시험 중 가용성 | 0.987131 |
| 주입 전 p95 | 79.03 ms |
| 장애 중 p95 | 10000.23 ms |
| 복구 후 p95 | 49.54 ms |
