# YoE 인프라 구축·검증 운영 가이드 (v2.1)

본 문서는 사전 실행 가이드(v2)를 바탕으로 제출 시점에 정리한 운영 절차서이다. AI 활용 및 실제 수행 기록은 `ai-log.md`, 실측 결과와 변경 사항은 `REPORT.md`를 참조한다. 명령은 별도 경로 지시가 없으면 VPN에 연결한 PC의 저장소 루트에서 실행한다.
Windows 는 **Git Bash** 를 쓴다 (9주차와 같다). 캡처는 `evidence/` 아래에 표의 이름 그대로 저장한다.

> 원칙
> - 콘솔에서 자원을 만들지 않는다. 콘솔은 화면 확인과 **S1 에서 멈춘 VM 을 Start** 할 때만 쓴다.
> - apply 는 항상 `tools/policy-check.sh` → `tools/apply.sh` 순서로 한다. 정책 검사와 변경 승인 기록이 자동으로 남는다 (S3 근거).
> - API 키, 비밀번호, tfvars 값은 AI 대화와 캡처에 넣지 않는다. 캡처에서 공용 IP 는 가린다.

사전 예상 소요 (실측 시간 아님): 준비 30분 → 배포 20분 → 측정 1시간 → 시나리오 1시간 30분

---

## 0. 준비 (30분)

| 확인 | 방법 |
|---|---|
| Terraform 1.5 이상 | `terraform version` |
| Docker Desktop 실행 중 | `docker run --rm hello-world` (k6·분석 스크립트를 컨테이너로 돌린다) |
| 학교 VPN 연결, 본인 VPN 대역 | Windows `ipconfig` 의 VPN 어댑터 주소 (보통 192.0.2.x → `192.0.2.0/24`) |
| **이전 주차 VM 없음** | 콘솔 Compute > Instances 가 비어 있어야 한다. 이번 구성이 학생 한도 6 vCPU 를 꽉 채운다 |

### 0-1. SSH 키 (운영자용, 개발자용)
```bash
ssh-keygen -t ed25519 -f ~/.ssh/yoe_ed25519 -C yoe-ops -N ""        # 운영자 (지금 사용)
ssh-keygen -t ed25519 -f ~/.ssh/yoe_dev_ed25519 -C yoe-dev -N ""    # 개발자 (S3 개선 때 사용)
cat ~/.ssh/yoe_ed25519.pub
```

### 0-2. tfvars
```bash
cd terraform && cp terraform.tfvars.example terraform.tfvars
# 비밀번호 7개 (24자): console, db_admin, db_app, db_replication, db_monitor, cache, grafana
for i in 1 2 3 4 5 6 7; do openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; echo; done
# pg_api_key, backup_passphrase (24자) 2개
for i in 1 2; do openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24; echo; done
# pii_encryption_key (43자)
openssl rand -base64 32 | tr '+/' '-_' | tr -d '='
# session_secret (40자)
openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40; echo
```
`api_key`, `secret_key` 는 콘솔 > 프로필 > 사용자 상세 > API 키. `ssh_public_key` 에 위 운영자 공개키 한 줄.
처음에는 스위치를 모두 기본값으로 둔다: `auto_failover = false`, `strict_egress = false`, `compliance_hardening = false`.

---

## 1. 코드 점검 (5분)
```bash
cd terraform
terraform init
terraform fmt -check -recursive && terraform validate
terraform test                                    # 자격증명 없이 설계 검증 8건
cd ..
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W 2>/dev/null || pwd)":/src aquasec/trivy:0.57.1 config /src
```
캡처: `01-terraform-test.png`, `02-trivy.png`

---

## 2. 배포 (20분)
```bash
tools/policy-check.sh        # plan → 정책 R1~R7 검사
tools/apply.sh               # plan 요약을 보고 승인자·사유 입력 → apply (evidence/changes/ 에 기록)
tools/setup-ops.sh           # 접속 파일 생성 + 6개 노드 provision=ok 확인
```
- apply 순서: VM 6대 → 네트워크 규칙 → 각 VM 에 SSH 로 들어가 설치. data-2·3 은 data-1 이 뜰 때까지 기다린다 (최대 10분).
- 실패하면 `tools/policy-check.sh && tools/apply.sh` 를 한 번 더 (설치 단계만 다시 돈다). 그래도 실패하면 로그를 확인하고 민감 정보를 제거한 뒤 원인과 조치 결과를 기록한다.

| 캡처 | 내용 |
|---|---|
| `03-apply-complete.png` | Apply complete + outputs (IP 가림) |
| `04-console-instances.png` | 콘솔 인스턴스 6대 |
| `05-shop.png` | 브라우저 `https://<service_ip>/` (인증서 경고 → 계속) → 로그인(user0001@yoe.test / yoe-test-1234) → 장바구니 → 주문 → 결제 완료 화면 |
| `06-grafana.png` | Grafana(`http://<admin_ip>:3000`, admin) > YoE > YoE Overview |
| `07-prom-targets.png` | Prometheus > Status > Targets 전부 UP |

---

## 3. 측정 (1시간)

### 3-1. 재현성: destroy → apply (20분)
```bash
measure/rebuild-time.sh          # evidence/rebuild/<시각>/summary.txt
```
끝나면 테스트 회원이 다시 만들어질 때까지 1분 기다린 뒤 다음으로.

### 3-2. 부하 테스트와 병목 (3회, 각 약 7분)
조건은 tfvars 를 바꾸고 `tools/policy-check.sh && tools/apply.sh` 로 반영한다 (앱만 다시 구성).

| 회차 | tfvars | 명령 |
|---|---|---|
| L1 기준선 | `app_cache_enabled=false`, `app_read_from_standby=false` | `measure/load-test.sh L1-nocache ramp -e MAX_RPS=200 -e STEPS=5` |
| L2 캐시+읽기 분산 | `app_cache_enabled=true`, `app_read_from_standby=true` | `measure/load-test.sh L2-cache ramp -e MAX_RPS=200 -e STEPS=5` |
| L3 세일 오픈 | L2 그대로 | `measure/load-test.sh L3-sale sale -e RATE=120 -e DURATION=90s` |

- 각 결과 폴더: `brief.json`(RPS, p95), `prom_snapshot.md`(노드별 CPU — 먼저 100% 에 닿는 노드가 병목), `payment_verification.md`(중복 결제·손실 0 확인)
- 200 RPS 에서도 여유가 있으면 `MAX_RPS=400` 으로 한 번 더.
- 부하 중 Grafana 캡처: `10-L1.png`, `11-L2.png`, `12-L3.png`

### 3-3. 백업·복구 RPO/RTO (3분)
```bash
measure/backup-restore-drill.sh      # evidence/backup-drill/<시각>/result.md (결제 원장 보호 확인 포함)
```

---

## 4. 시나리오 (1시간 30분) — 순서대로

### S1 장애 (40분)
1. `scenarios/s1-node-failure/run.sh before`
   - 1분 뒤 app-1 과 DB primary 가 꺼진다. **운영자 역할**: Grafana 또는 `http://<admin_ip>:9093` 에서 `PostgresPrimaryMissing` 을 직접 보고 Enter.
   - 끝나면 안내대로 콘솔에서 꺼진 VM 2대 Start → `scenarios/s1-node-failure/recover.sh <RUN_DIR>`
   - 캡처: `20-s1-before-alert.png`, `21-s1-before-grafana.png`
2. 개선: tfvars `auto_failover = true` → `tools/policy-check.sh && tools/apply.sh` (사유: "S1 개선")
   - 캡처: `22-s1-plan.png` (terraform_data.provision["mon"] 만 바뀌는 plan)
3. `scenarios/s1-node-failure/run.sh after` → VM Start → `recover.sh <RUN_DIR>`
   - 캡처: `23-s1-after-grafana.png`

### S4 보안 사고 (25분)
1. `scenarios/s4-secret-egress/run.sh before` → `UnexpectedEgress` 경보를 보고 Enter (증거 수집·격리 자동)
   - 캡처: `30-s4-alert.png`, `31-s4-egress-panel.png`
2. 근절: `scenarios/s4-secret-egress/README.md` 대응 절차 4 (DB 앱 비밀번호·PG 키·세션 키 교체)
3. 개선: tfvars `strict_egress = true` + `terraform/policy/egress.rego` 의 `warn contains msg` → `deny contains msg`
   → `tools/policy-check.sh && tools/apply.sh`
   - 캡처: `32-s4-policy-deny.png` ← 규칙 강화 뒤 `tools/policy-check.sh -var strict_egress=false` 가 거부되는 화면
4. `scenarios/s4-secret-egress/run.sh after` → 캡처 `33-s4-blocked.png`

### S3 규제 (20분)
1. `scenarios/s3-regulation/check.sh before` → 캡처 `40-s3-before.png`
2. 개선: tfvars `compliance_hardening = true`, `dev_ssh_public_key = "<~/.ssh/yoe_dev_ed25519.pub 내용>"`
   → `tools/policy-check.sh && tools/apply.sh`
3. 5분 기다린 뒤 (접근 기록이 쌓이도록) `ssh -i ~/.ssh/yoe_dev_ed25519 -p 2201 dev@<admin_ip> 'sudo -n true'` (거부돼야 정상)
4. `scenarios/s3-regulation/check.sh after` → 캡처 `41-s3-after.png`

### 마무리 측정 (5분)
```bash
measure/backup-restore-drill.sh      # 암호화된 백업으로 한 번 더 (S3 개선 뒤)
measure/slo-report.sh 24h            # 시나리오 장애 구간을 포함한 SLO 실측
measure/backup-pull.sh               # 오프사이트 사본
```

---

## 5. 결과 검증 및 제출

1. `evidence/` 및 `scenarios/*/runs/`의 측정 결과와 보고서 수치를 대조한다. 실패 기록은 원인 및 재측정 결과와 함께 보존한다.
2. `REPORT.md`와 `REPORT.pdf`의 수치·그림·결론이 일치하는지 확인한다. `ai-log.md`에는 실제 AI 활용 범위와 검증 결과를 기록한다.
3. 시크릿 검사 및 제출 제외 파일 확인 후 `tools/make-submission.sh <학번> <이름>`으로 제출 ZIP을 생성한다.
4. 제출 ZIP 내부의 최상위 폴더는 학번으로 구성한다. 보고서 이미지와 증빙 파일의 누락 여부를 확인한다.
5. 제출 후 자원 정리 여부를 확인한다.

---

## 막혔을 때
| 증상 | 조치 |
|---|---|
| apply 중 `resource limit` | 이전 VM 이 남아 있다. 콘솔에서 확인 후 그 폴더에서 destroy |
| provisioner `timeout` / SSH 실패 | VPN 연결, `admin_cidrs` 가 본인 VPN 대역을 포함하는지 |
| `network offering` 오류 | 콘솔 Add Network 화면의 오퍼링 이름을 `network_offering` 변수로 |
| 로그인 401 (k6 setup 실패) | 배포 직후 테스트 회원을 만드는 중이다. 1~2분 뒤 다시 |
| 결제가 계속 503 | Grafana '동기 standby 수' 가 0 이면 정상 동작(fail-closed). data 노드 상태 확인 |
| k6 가 서비스에 닿지 않음 (docker) | Docker Desktop 재시작, 또는 k6 를 PC 에 설치 (`winget install k6`) → 스크립트가 자동으로 로컬 k6 사용 |
