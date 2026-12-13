# S4 보안 사고: 비정상 외부 통신과 시크릿 유출이 의심된다

## 상황 설정 (모의, 안전 규칙 준수)
- 개발자가 PG(결제대행) 가맹점 비밀 키가 든 `payment.env` 를 저장소에 커밋했고, 같은 키가 app-2 에 배포됐다.
  가맹점 키가 새면 남이 우리 이름으로 결제·취소를 요청할 수 있다 → 결제 정확성(1순위)과 직결된다.
- app-2 의 감염된 의존성이 그 키를 5초마다 '공격자 서버'로 보낸다 (연결을 유지하는 C2 방식).
- **안전 장치**: 키는 실행 때 만든 가짜 값(`yoe_live_SIMULATED_...`), 공격자 서버는 본인 환경의 mon:4444 (전송 시각·크기만 기록, 내용 저장 안 함),
  외부 점검은 github.com:22 에 **연결 가능 여부만** 확인한다. 타인 시스템 대상 시험과 실제 공격 도구는 쓰지 않는다.

## 대응 목표

| 목표 | 값 |
|---|---|
| 탐지 (주입 → 경보) | 1분 이내 |
| 격리 (경보 → 유출 통신 차단) | 5분 이내 |
| 유출 전송 횟수 | before: 측정, after: **0회** |
| 저장소 커밋 단계에서 키 차단 | CI(gitleaks)에서 실패 |

## 재현과 측정 방법
```bash
scenarios/s4-secret-egress/run.sh before    # strict_egress=false
# (개선) strict_egress=true + egress.rego warn→deny → policy-check → apply
scenarios/s4-secret-egress/run.sh after
```
결과: `runs/<시각>-<mode>/summary.md`, `sink.jsonl`(유출 수신 기록), `evidence-app-2/`(격리 전 휘발성 증거), `gitleaks.txt`

## 대응 절차 (runbook)
1. **탐지**: `UnexpectedEgress` (허용 목록 밖 목적지로의 TCP 연결) 경보 → Grafana S4 패널에서 호스트와 목적지 확인
2. **증거 보존**: 격리 전에 연결 목록, 프로세스, 저널, 방화벽 상태 수집 (`collect-evidence.sh`, 자동)
3. **격리**: 의심 프로세스 중지 + 해당 목적지 호스트 방화벽 차단 (자동). 필요하면 LB 에서 app-2 제외
   (`app_count` 는 줄이지 않고, 원인 제거 전까지 app-2 를 재구성: `terraform apply -replace='terraform_data.provision["app-2"]'`)
4. **근절**: app-2 가 읽을 수 있던 시크릿을 모두 교체한다 (가짜 키는 폐기 목록에 기록).
   - PG 가맹점 키 `pg_api_key`, 로그인 서명 키 `session_secret`: tfvars 값만 바꾸면 apply 가 mon(모의 PG)과 app 을 다시 구성
   - DB 앱 계정 비밀번호: DB 쪽을 먼저 바꾼 뒤 tfvars 를 같은 값으로
   ```bash
   NEW=$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24)
   scenarios/s4-secret-egress/rotate-db-app-password.sh "$NEW"   # DB 의 비밀번호를 먼저 바꾼다
   # terraform.tfvars: db_app_password = "$NEW", pg_api_key / session_secret 도 새 값
   tools/policy-check.sh && tools/apply.sh -parallelism=1          # app 을 한 대씩 다시 구성
   ```
   - 개인정보 암호화 키(`pii_encryption_key`)는 교체하면 저장된 암호문을 다시 암호화해야 한다 → 남은 과제(키 버전 관리)
5. **복구 확인**: 예약 201, `UnexpectedEgress` 해소, 새 비밀번호로만 접속되는지 확인
6. **재발 방지** (아래 설계 변경)

## 조치와 설계 변경 (Terraform + 정책)
```diff
# terraform.tfvars
- strict_egress = false
+ strict_egress = true
```
- VR Egress: TCP `1-65535` + ICMP → TCP `53,80,443` + UDP `53,123`
- 호스트 방화벽: 아웃바운드 기본 거부 + 역할별 허용 목록 (app → DB 5432, 캐시 6379 만)
```diff
# terraform/policy/egress.rego
- warn contains msg if {
+ deny contains msg if {
```
- 넓은 Egress 를 다시 여는 변경은 plan 단계에서 거부된다 (Policy as Code)
- 호스트 방화벽: app 은 DB(5432)·캐시(6379)·모의 PG(9400)·DNS·HTTP(S)·NTP 로만 나갈 수 있다
- 저장소: CI 의 gitleaks 가 커밋 이력 전체를 검사 (`.github/workflows/iac-ci.yml`), 선택적으로 pre-commit 훅

## 전후 수치 비교

| 지표 | before | after |
|---|---|---|
| 탐지까지 (주입 → 경보) | ⟦⟧ s (UnexpectedEgress) | ⟦⟧ s (EgressBlocked) |
| 격리까지 | ⟦⟧ s (사람) | 0 s (기본 거부) |
| 공격자 서버가 받은 전송 횟수 | ⟦⟧ 회 | ⟦⟧ 회 |
| github.com:22 외부 연결 | ⟦open⟧ | ⟦blocked⟧ |
| 저장소 커밋의 키 탐지 (gitleaks) | 탐지 (exit 1) | 탐지 (exit 1) |

## 포스트모템 (초안)
- **요약**: app-2 에서 허용 목록 밖 목적지로의 지속 연결이 탐지됐다. 격리까지 ⟦⟧초 동안 가짜 결제 키가 ⟦⟧회 전송됐다.
- **근본 원인**: (1) 아웃바운드가 '기본 허용'이었다 — 인바운드만 좁히고 Egress 는 MVP 편의상 TCP 전체를 열어 두었다. (2) 시크릿이 파일로 배포되고 저장소에 커밋될 수 있었다.
- **잘된 점**: 연결 단위 감시(egress-watch)로 1분 안에 탐지했다. 격리 전에 증거를 남기는 절차가 자동화돼 있었다.
- **재발 방지**:
  | 조치 | 상태 |
  |---|---|
  | Egress 허용 목록(VR + 호스트) | 완료 (`strict_egress`) |
  | 넓은 Egress 금지 정책 warn → deny | 완료 (`policy/egress.rego`) |
  | CI gitleaks + pre-commit | 완료 |
  | 노출 가능 자격증명(PG 키, 세션 키, DB 앱 계정) 교체 절차 문서화·실행 | 완료 |
  | 시크릿을 환경 파일 대신 비밀 저장소(Vault 등)로 | 남은 과제 |
