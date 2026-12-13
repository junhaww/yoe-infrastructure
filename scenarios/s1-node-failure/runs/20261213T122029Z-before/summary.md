# 실행 요약: 20261213T122029Z-before

## 타임라인 (T+ 는 장애 주입 기준 초)

| 시각 (UTC) | T+ (s) | 주체 | 사건 | 내용 |
|---|---|---|---|---|
| 12:20:38.112 | -62.1 | system | precheck | mode=before primary=data-1 auto_failover=0 rate=30 duration=4m |
| 12:20:40.140 | -60.1 | system | load_start | steady 30 RPS (purchase 40%) for 4m |
| 12:21:40.207 | +0.0 | system | inject | poweroff app-1 + data-1 (DB primary) |
| 12:21:45.489 | +5.3 | auto | db_primary_lost | primary_count=0 standby_count=2 |
| 12:21:46.499 | +6.3 | user | user:first_error | k6 첫 실패 요청 |
| 12:21:47.431 | +7.2 | auto | watchdog:roles_changed | {"auto": false, "roles": {"data-1": null, "data-2": "standby", "data-3": "standby"}, "sync_standbys": 0} |
| 12:21:54.758 | +14.6 | human | ack_alert | operator acknowledged PostgresPrimaryMissing |
| 12:21:55.550 | +15.3 | auto | watchdog:manual_action_required | {"auto": false, "candidates": ["data-2", "data-3"], "missing_checks": 3} |
| 12:21:56.623 | +16.4 | auto | alert:firing:PostgresPrimaryMissing | 쓰기 가능한 DB(primary)가 없음 - 예약 불가 |
| 12:21:56.626 | +16.4 | auto | alert:firing:AppInstanceDown | API 인스턴스 https://172.29.9.11:8443/healthz 중단 |
| 12:22:06.616 | +26.4 | auto | alert:firing:NodeDown | 노드 172.29.9.11 응답 없음 |
| 12:22:06.617 | +26.4 | auto | alert:firing:NodeDown | 노드 172.29.9.21 응답 없음 |
| 12:22:06.618 | +26.4 | auto | alert:firing:CacheDown | 캐시 중단 - 앱은 DB 로 우회 (성능 저하) |
| 12:22:07.699 | +27.5 | auto | watchdog:roles_changed | {"auto": false, "roles": {"data-1": null, "data-2": "primary", "data-3": "standby"}, "sync_standbys": 0} |
| 12:22:09.080 | +28.9 | human | promote_done | manual promote + repoint remaining standby |
| 12:22:12.239 | +32.0 | auto | db_primary_restored | new primary=data-2 |
| 12:22:16.619 | +36.4 | auto | alert:firing:PostgresSyncStandbyMissing | 동기 standby 0대 - 결제 중단(fail-closed). 조회·장바구니는 정상 |
| 12:22:16.622 | +36.4 | auto | alert:resolved:PostgresPrimaryMissing | 쓰기 가능한 DB(primary)가 없음 - 예약 불가 |
| 12:22:36.616 | +56.4 | auto | alert:firing:HighErrorRate | 5xx 비율 40.63% |
| 12:23:51.616 | +131.4 | auto | alert:firing:ErrorBudgetFastBurn | 오류 예산 급속 소진 |
| 12:24:49.457 | +189.2 | user | user:last_error | k6 마지막 실패 요청 |
| 12:24:52.950 | +192.7 | system | load_end |  |
| 12:25:32.038 | +231.8 | human | repoint_fix | manual-promote 의 upstream 변경이 빈 주소로 실패(sudo 누락) → 수정 후 data-3 을 data-2 로 재지정 |
| 12:25:36.596 | +236.4 | auto | payments_resumed | sync standbys=1 (repoint 수정 후) |
| 12:25:46.634 | +246.4 | auto | alert:resolved:PostgresSyncStandbyMissing | 동기 standby 0대 - 결제 중단(fail-closed). 조회·장바구니는 정상 |
| 12:25:56.180 | +256.0 | human | vm_start_requested | console Start: app-1 + old primary |
| 12:25:56.634 | +256.4 | auto | alert:resolved:HighErrorRate | 5xx 비율 68.35% |
| 12:26:41.615 | +301.4 | auto | alert:firing:PostgresOneSyncStandbyLeft | 동기 standby 1대만 남음 - 1대 더 잃으면 결제 중단 |
| 12:26:53.577 | +313.4 | auto | watchdog:roles_changed | {"auto": false, "roles": {"data-1": "standby", "data-2": "primary", "data-3": "standby"}, "sync_standbys": 2} |
| 12:26:56.475 | +316.3 | auto | ssh_back:app-1 |  |
| 12:26:56.639 | +316.4 | auto | alert:resolved:NodeDown | 노드 172.29.9.21 응답 없음 |
| 12:26:56.641 | +316.4 | auto | alert:resolved:CacheDown | 캐시 중단 - 앱은 DB 로 우회 (성능 저하) |
| 12:26:57.377 | +317.2 | auto | ssh_back:app-2 |  |
| 12:26:58.443 | +318.2 | auto | ssh_back:data-1 |  |
| 12:26:59.340 | +319.1 | auto | ssh_back:data-2 |  |
| 12:27:00.366 | +320.2 | auto | ssh_back:data-3 |  |
| 12:27:01.617 | +321.4 | auto | alert:resolved:PostgresOneSyncStandbyLeft | 동기 standby 1대만 남음 - 1대 더 잃으면 결제 중단 |
| 12:27:01.737 | +321.5 | auto | redundancy_restored | primary=data-2 standby=2 sync=2 |
| 12:27:01.897 | +321.7 | auto | lb_ok |  |
| 12:27:06.639 | +326.4 | auto | alert:resolved:NodeDown | 노드 172.29.9.11 응답 없음 |
| 12:27:06.642 | +326.4 | auto | alert:resolved:AppInstanceDown | API 인스턴스 https://172.29.9.11:8443/healthz 중단 |

## 핵심 수치

| 지표 | 값 |
|---|---|
| 탐지까지 (주입 → 첫 경보/감시기 인지) | 7.2 s |
| DB 승격 완료까지 | 28.9 s |
| 쓰기 가능한 DB 복구까지 | 32.0 s |
| 사용자 영향 시간 (주입 → 마지막 실패 요청) | 189.25 s |
| 오류 구간 길이 (첫 실패 → 마지막 실패) | 182.96 s |
| 실패 요청 / 전체 | 6184 / 13827 |
| 시험 중 가용성 | 0.552759 |
| 주입 전 p95 | 45.11 ms |
| 장애 중 p95 | 80.92 ms |
