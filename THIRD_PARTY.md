# 오픈소스 사용 목록

수정 없이 사용했다. 소스 코드를 복사해 넣은 것은 없다. 컨테이너 이미지는 각 프로젝트의 공식 배포본이다.

| 이름 | 버전 | 라이선스 | 출처 | 용도 / 조건 |
|---|---|---|---|---|
| Terraform | 1.5 이상 | BUSL-1.1 (1.6+) | https://github.com/hashicorp/terraform | 인프라 배포 도구로 사용만 (경쟁 제품 제공 아님) |
| OpenTofu | 1.8.8 | MPL-2.0 | https://github.com/opentofu/opentofu | 개발 중 검증용 (Terraform 호환) |
| terraform-provider-cloudstack | 0.5.0 | Apache-2.0 | https://github.com/cloudstack/terraform-provider-cloudstack | Solid Cloud 자원 관리 |
| PostgreSQL (docker postgres) | 16.6 | PostgreSQL License | https://www.postgresql.org | DB |
| Valkey | 8.0.1 | BSD-3-Clause | https://github.com/valkey-io/valkey | 캐시 (Redis 7.4+ 의 RSALv2/SSPL 조건을 피하려고 선택) |
| FastAPI | 0.115.6 | MIT | https://github.com/fastapi/fastapi | API |
| Uvicorn | 0.32.1 | BSD-3-Clause | https://github.com/encode/uvicorn | ASGI 서버 |
| psycopg / psycopg-pool | 3.2.3 | LGPL-3.0 | https://github.com/psycopg/psycopg | DB 드라이버 (수정 없이 동적 사용, LGPL 조건 충족) |
| redis-py | 5.2.1 | MIT | https://github.com/redis/redis-py | 캐시 클라이언트 |
| cryptography | 44.0.0 | Apache-2.0 / BSD-3-Clause | https://github.com/pyca/cryptography | 개인정보 필드 AES-GCM |
| Python (공식 이미지) | 3.12-slim | PSF-2.0 | https://hub.docker.com/_/python | 앱·감시기·모의 PG 실행 |
| PostgreSQL client (Ubuntu 패키지) | 16 | PostgreSQL License | https://www.postgresql.org | mon 백업 (pg_dump) |
| rsyslog (Ubuntu 기본) | 배포판 버전 | GPL-3.0 / LGPL / ASL-2.0 | https://github.com/rsyslog/rsyslog | 접근 기록 중앙 수집 (설정만, 배포하지 않음) |
| prometheus-client (Python) | 0.21.1 | Apache-2.0 | https://github.com/prometheus/client_python | 앱 지표 |
| Prometheus | 2.55.1 | Apache-2.0 | https://github.com/prometheus/prometheus | 지표 수집 |
| Alertmanager | 0.27.0 | Apache-2.0 | https://github.com/prometheus/alertmanager | 경보 |
| node_exporter (Ubuntu 패키지) | 배포판 버전 | Apache-2.0 | https://github.com/prometheus/node_exporter | 호스트 지표 |
| blackbox_exporter | 0.25.0 | Apache-2.0 | https://github.com/prometheus/blackbox_exporter | 헬스 점검 |
| postgres_exporter | 0.16.0 | Apache-2.0 | https://github.com/prometheus-community/postgres_exporter | DB 지표 |
| redis_exporter | 1.66.0 | MIT | https://github.com/oliver006/redis_exporter | 캐시 지표 |
| Grafana OSS | 11.3.1 | AGPL-3.0 | https://github.com/grafana/grafana | 대시보드. 수정·재배포 없이 내부 사용 (AGPL 의 소스 공개 의무 발생 조건에 해당하지 않음) |
| k6 | 0.54.0 | AGPL-3.0 | https://github.com/grafana/k6 | 부하 테스트 도구로 사용만 |
| Docker Engine / Compose v2 (Ubuntu 패키지) | 배포판 버전 | Apache-2.0 | https://github.com/moby/moby | 컨테이너 실행 |
| TFLint | 0.53.0 | MPL-2.0 | https://github.com/terraform-linters/tflint | 정적 분석 |
| Trivy | 0.57.1 | Apache-2.0 | https://github.com/aquasecurity/trivy | 설정 스캔 |
| Checkov | 3.4.14 | Apache-2.0 | https://github.com/bridgecrewio/checkov | 설정·시크릿 스캔 |
| Conftest / OPA | 0.56.0 | Apache-2.0 | https://github.com/open-policy-agent/conftest | Policy as Code |
| gitleaks | 8.21.2 | MIT | https://github.com/gitleaks/gitleaks | 시크릿 스캔 |
| ShellCheck | 0.10.0 | GPL-3.0 | https://github.com/koalaman/shellcheck | 스크립트 점검 도구로 사용만 (배포하지 않음) |
| Graphviz | 배포판 버전 | EPL-1.0 | https://graphviz.org | 구성도 생성 |

서비스 이름 'YoE' 는 과제용으로 지은 이름이다. 화면 디자인과 문구는 직접 작성했다. 상품·회원·결제 데이터는 모두 가상이며 결제는 모의 PG 로만 처리한다.
