# ---------------------------------------------------------------------------
# 접속 정보 (실제 값은 terraform.tfvars 에만 둔다. 저장소에는 .example 만 올린다)
# ---------------------------------------------------------------------------
variable "api_url" {
  description = "CloudStack API 엔드포인트 (Solid Cloud)"
  type        = string
  default     = "https://cloud.example.invalid/client/api"
}

variable "api_key" {
  description = "Solid Cloud API Key"
  type        = string
  sensitive   = true
}

variable "secret_key" {
  description = "Solid Cloud Secret Key"
  type        = string
  sensitive   = true
}

variable "name_prefix" {
  description = "자원 이름 접미사 (학번)"
  type        = string

  validation {
    condition     = can(regex("^[0-9a-z-]{3,20}$", var.name_prefix))
    error_message = "name_prefix 는 소문자, 숫자, - 로 3~20자여야 한다."
  }
}

variable "zone_name" {
  description = "Zone 이름"
  type        = string
  default     = "LAB"
}

variable "template_regex" {
  description = "Featured 템플릿 이름 정규식 (앵커 필수)"
  type        = string
  default     = "^Ubuntu_24.04$"
}

# ---------------------------------------------------------------------------
# 네트워크
# ---------------------------------------------------------------------------
variable "network_offering" {
  description = "격리 네트워크 오퍼링. 콘솔에는 'Offering for Isolated networks with Source Nat service enabled' 로 보인다"
  type        = string
  default     = "DefaultIsolatedNetworkOfferingWithSourceNatService"
}

variable "network_cidr" {
  description = "격리 네트워크 대역"
  type        = string
  default     = "172.29.9.0/24"
}

variable "admin_cidrs" {
  description = "관리 접속(SSH, Grafana, Prometheus)과 서비스 접속을 허용할 출발지. 학교 VPN 대역만 넣는다"
  type        = list(string)
  default     = ["192.0.2.0/24"]

  validation {
    condition     = !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs 에 0.0.0.0/0 을 넣지 않는다 (VPN 대역만 허용)."
  }
}

variable "service_cidrs" {
  description = "서비스(HTTPS 443) 접속을 허용할 출발지. 기본은 VPN 대역"
  type        = list(string)
  default     = ["192.0.2.0/24"]
}

variable "strict_egress" {
  description = "S4 개선: true 면 VR Egress 를 DNS/HTTP/HTTPS/NTP 로 좁히고, 호스트 방화벽의 아웃바운드도 허용 목록 방식으로 바꾼다"
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# 컴퓨트 (학생 한도 6 vCPU / 12GB 안에서 설계)
# ---------------------------------------------------------------------------
variable "app_count" {
  description = "API 서버 대수. app 2 + data 3 + mon 1 = 6 vCPU 로 학생 한도(6 vCPU/12GB)를 채우므로 2대 고정"
  type        = number
  default     = 2

  validation {
    condition     = var.app_count == 2
    error_message = "app_count 는 2 (DB 3대 구성에서 학생 쿼터 6 vCPU 를 넘지 않기 위함)."
  }
}

variable "app_offering" {
  description = "API 서버 오퍼링"
  type        = string
  default     = "Small"
}

variable "data_offering" {
  description = "DB/캐시 노드 오퍼링"
  type        = string
  default     = "Small"
}

variable "mon_offering" {
  description = "모니터링 노드 오퍼링"
  type        = string
  default     = "Small"
}

variable "root_disk_size" {
  description = "루트 디스크 크기(GB)"
  type        = number
  default     = 20
}

# ---------------------------------------------------------------------------
# 접속 키 (공개키만 VM 에 들어간다. 개인키 경로는 provisioner 접속에만 쓴다)
# ---------------------------------------------------------------------------
variable "ssh_public_key" {
  description = "ubuntu 계정에 넣을 SSH 공개키 (ssh-ed25519 ...)"
  type        = string
}

variable "ssh_private_key_path" {
  description = "provisioner 가 접속할 때 쓸 개인키 파일 경로 (예: ~/.ssh/yoe_ed25519)"
  type        = string
  default     = "~/.ssh/yoe_ed25519"
}

variable "console_password" {
  description = "VNC 콘솔 비상 로그인용 ubuntu 비밀번호. SSH 비밀번호 로그인은 끈다"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{12,64}$", var.console_password))
    error_message = "console_password 는 영문, 숫자, _ - 로 12자 이상."
  }
}

# ---------------------------------------------------------------------------
# 애플리케이션 시크릿
# ---------------------------------------------------------------------------
variable "db_admin_password" {
  description = "PostgreSQL postgres(관리자) 비밀번호"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.db_admin_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "db_app_password" {
  description = "앱 전용 DB 계정(yoe) 비밀번호"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.db_app_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "db_replication_password" {
  description = "복제 계정(replicator) 비밀번호"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.db_replication_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "db_monitor_password" {
  description = "운영 감시 계정(opsmon) 비밀번호: 지표 수집, 백업, 승격만 할 수 있는 최소 권한 계정"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.db_monitor_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "cache_password" {
  description = "Valkey(캐시) 비밀번호"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.cache_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "grafana_admin_password" {
  description = "Grafana admin 비밀번호"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{16,64}$", var.grafana_admin_password))
    error_message = "영문, 숫자, _ - 만 써서 16~64자로 정한다 (env 파일과 연결 문자열에 따옴표 없이 들어간다)."
  }
}

variable "pii_encryption_key" {
  description = "개인정보 필드 암호화 키 (AES-256-GCM, 32바이트를 URL-safe base64 로, 43자)"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{43,128}$", var.pii_encryption_key))
    error_message = "영문, 숫자, _ - 만 써서 43자 이상 (README 의 생성 명령 사용)."
  }
}

variable "session_secret" {
  description = "로그인 토큰 서명 키 (HMAC-SHA256)"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{32,128}$", var.session_secret))
    error_message = "영문, 숫자, _ - 만 써서 32자 이상 (README 의 생성 명령 사용)."
  }
}

variable "pg_api_key" {
  description = "모의 PG 가맹점 비밀 키 (앱이 PG 를 호출할 때 쓴다. S4 유출 대상의 진짜 버전)"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{24,128}$", var.pg_api_key))
    error_message = "영문, 숫자, _ - 만 써서 24자 이상 (README 의 생성 명령 사용)."
  }
}

variable "backup_passphrase" {
  description = "백업 파일 암호화 암호 (compliance_hardening = true 일 때 사용)"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{24,128}$", var.backup_passphrase))
    error_message = "영문, 숫자, _ - 만 써서 24자 이상 (README 의 생성 명령 사용)."
  }
}

# ---------------------------------------------------------------------------
# 앱 동작 스위치 (측정 전후 비교용)
# ---------------------------------------------------------------------------
variable "app_cache_enabled" {
  description = "조회 API 캐시 사용 여부"
  type        = bool
  default     = true
}

variable "app_read_from_standby" {
  description = "상품 조회 쿼리를 standby 로 보낼지 여부 (읽기 분산). 주문·결제는 항상 primary"
  type        = bool
  default     = true
}

variable "auto_failover" {
  description = "S1 개선: DB 자동 페일오버 사용 여부. false 면 경보만 내고 사람이 승격한다"
  type        = bool
  default     = false
}

variable "backup_interval_seconds" {
  description = "논리 백업 주기(초). 최악의 RPO 와 같다"
  type        = number
  default     = 300

  validation {
    condition     = var.backup_interval_seconds >= 60 && var.backup_interval_seconds <= 3600
    error_message = "백업 주기는 60~3600초."
  }
}

variable "compliance_hardening" {
  description = "S3 개선: 접근 기록 중앙 수집·1년 보존, 백업 암호화, 운영(ubuntu)·개발(dev) 접근 분리"
  type        = bool
  default     = false
}

variable "dev_ssh_public_key" {
  description = "개발자(dev) 계정 공개키. compliance_hardening = true 일 때 읽기 전용 계정으로 들어간다"
  type        = string
  default     = ""
}

variable "common_tags" {
  description = "모든 자원에 붙일 태그"
  type        = map(string)
  default = {
    project = "yoe"
    course  = "infra-final"
  }
}
