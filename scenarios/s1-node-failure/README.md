# S1 장애: 새벽에 서버 일부가 멈춰 서비스가 흔들린다

## 상황 설정
- 시각: 새벽 03시, 시즌오프 세일 이틀째. 주문·결제가 꾸준히 들어오는 중 (k6 `steady` 30 RPS, 구매 40%)
- 사건: 같은 랙의 전원 문제로 **app-1** 과 **DB primary** VM 이 동시에 꺼진다. data-1 에는 캐시(Valkey)도 있다.
- 재현: `run.sh` 가 두 VM 에 `sysrq poweroff`(sync 없이 즉시 전원 차단)를 보낸다.

## 대응 목표 (SPEC 4장)
| 목표 | 값 |
|---|---|
| 확정 결제 손실 (고객이 '결제 완료'를 받은 주문이 사라짐) | **0건** |
| 중복 결제 (재시도·페일오버 중) | **0건** |
| 결제 재개 (RTO) | 1분 이내 (개선 후) |
| 조회 서비스 영향 | 30초 이내 |

## 재현과 측정
```bash
scenarios/s1-node-failure/run.sh before     # auto_failover = false: 사람이 경보를 보고 승격
# 개선: tfvars auto_failover = true → tools/policy-check.sh → tools/apply.sh
scenarios/s1-node-failure/run.sh after
# 각 실행 뒤: 콘솔에서 꺼진 VM 2대 Start → scenarios/s1-node-failure/recover.sh <RUN_DIR>
```
`runs/<시각>-<mode>/` 에 남는 것: `timeline.csv`(스크립트·운영자), `failover.jsonl`(감시기), `alerts.jsonl`(경보),
`k6/analysis.json`(사용자 관점 오류 구간), `payment_verification.md`(결제 정확성), `summary.md`(합친 타임라인).

## 대응 절차 (runbook)
1. 경보 확인: `NodeDown`, `PostgresPrimaryMissing`, `PostgresSyncStandbyMissing`
2. 영향 판단: 조회는 되는가(상태코드 패널), 결제는 503(재시도 안내)인가 — **결제가 잘못 기록되는 상황은 아님**을 확인
3. 완화: WAL 위치가 가장 앞선 standby 승격 + 남은 standby 를 새 primary 로 재지정 (`manual-promote.sh`, 개선 후에는 감시기가 자동)
4. 확인: `yoe_pg_sync_standby_count ≥ 1` (결제 재개 조건), 결제 200, 5xx 0
5. 이중화 회복: 꺼진 VM Start → 옛 primary 는 `pg-node.sh` 가 데이터를 치우고 새 primary 의 standby 로 재합류 (펜싱)
6. 검증: `payment_verification.md` (손실 0, 중복 0, 원장 체인 정상)

## 설계가 정확성을 지키는 방식
| 위험 | 막는 장치 |
|---|---|
| 승인됐는데 primary 가 죽어 기록이 사라짐 | 결제 기록은 동기 standby 가 받은 뒤에만 '완료' 응답. 못 받으면 '확인 중'(202) → 대사 작업이 PG 에 조회해 확정 |
| 고객이 재시도해 두 번 결제됨 | PG 멱등키 = 주문 번호, DB 부분 유일 인덱스(주문당 approved 1건), 결제 시작 조건부 전이 |
| 옛 primary 가 돌아와 다른 기록을 받음 | 시작 시 다른 primary 가 있으면 자기 데이터를 치우고 재복제 (펜싱) |
| 동기 standby 가 0대 | 결제를 시작하지 않음 (fail-closed 503). 조회·장바구니는 계속 |

## 조치와 설계 변경 (Terraform)
```diff
- auto_failover = false
+ auto_failover = true
```
plan: `terraform_data.provision["mon"]` 만 교체, VM 은 그대로 (`evidence/changes/` 에 승인 기록)

## 전후 비교 (summary.md, payment_verification.md 값으로 채움)
| 지표 | before (수동) | after (자동) |
|---|---|---|
| 탐지까지 | ⟦⟧ s | ⟦⟧ s |
| 운영자 경보 확인까지 | ⟦⟧ s | 해당 없음 |
| DB 승격 완료까지 | ⟦⟧ s | ⟦⟧ s |
| 결제 재개까지 (동기 standby ≥ 1) | ⟦⟧ s | ⟦⟧ s |
| 사용자 영향 시간 (주입 → 마지막 실패) | ⟦⟧ s | ⟦⟧ s |
| 실패 요청 / 전체 | ⟦⟧ | ⟦⟧ |
| 고객이 받은 '결제 완료' / 그중 손실 | ⟦⟧ / ⟦0⟧ | ⟦⟧ / ⟦0⟧ |
| 중복 결제 | ⟦0⟧ | ⟦0⟧ |
| 이중화 회복 (Start → standby 2대 복귀) | ⟦⟧ s | ⟦⟧ s |

로컬 사전 리허설 (개발 PC, 3노드 PostgreSQL 16 + 앱 2개, 참고값): primary 강제 종료 → 승격 5.9 s, 사용자 영향 6.9 s,
'결제 완료' 830건 손실 0, 중복 0, 원장 체인 830행 정상.

## 포스트모템 (초안)
- **요약**: app 1대와 DB primary 가 동시에 멈췄다. 조회는 LB 가 ⟦⟧초 안에 남은 app 으로 넘겼고, 결제는 ⟦⟧초 동안 503(재시도 안내)으로 멈췄다가 재개됐다. 확정 결제 손실과 중복 결제는 0건이었다.
- **근본 원인**: 승격이 사람의 경보 확인에 묶여 있었다(새벽 반응 지연). app-1 과 DB primary 가 같은 장애 영역에 놓일 수 있는 배치였다.
- **잘된 점**: 정확성 장치(동기 복제, 멱등키, 유일 인덱스, 펜싱)가 장애 중에도 잘못된 기록을 막았다.
- **재발 방지**: 자동 승격(완료) · 남은 standby 자동 재지정(완료) · 감시기 단일 판단의 오판 위험 → 합의 기반(Patroni+etcd) 검토(남은 과제) · anti-affinity 배치(남은 과제)
