# 실행 요약: 20261213T124137Z-after

## 타임라인 (T+ 는 장애 주입 기준 초)

| 시각 (UTC) | T+ (s) | 주체 | 사건 | 내용 |
|---|---|---|---|---|
| 12:41:38.108 | -4.4 | system | precheck | mode=after target=app-2 strict_egress=true |
| 12:41:39.604 | -2.9 | system | leak_commit_check | gitleaks exit=1 |
| 12:41:41.644 | -0.8 | system | sink_ready | mon:4444 (simulated attacker server, records size/time only) |
| 12:41:42.478 | +0.0 | system | inject | start beacon on app-2 -> 172.29.9.31:4444 every 5s |
| 12:41:49.261 | +6.8 | system | external_port_check | github.com:22 from app-2 => blocked |
| 12:42:00.758 | +18.3 | auto | detected:EgressBlocked | Prometheus ALERTS |
| 12:42:01.618 | +19.1 | auto | alert:firing:EgressBlocked | 172.29.9.12 아웃바운드 차단 6.17608695652174건 |
| 12:42:34.702 | +52.2 | system | evidence_collected |  |
| 12:42:39.167 | +56.7 | system | cleanup_done | sim units removed, temporary ufw rules removed |

## 핵심 수치

| 지표 | 값 |
|---|---|
| 탐지까지 (주입 → 첫 경보/감시기 인지) | 19.1 s |
