# 자격증명 없이 plan 단계의 설계를 검증한다 (mock provider). 실행: terraform test (또는 tofu test)
mock_provider "cloudstack" {
  mock_data "cloudstack_zone" {
    defaults = { id = "zone-0001", name = "LAB" }
  }
  mock_data "cloudstack_template" {
    defaults = { id = "tmpl-ubuntu-2404" }
  }
  mock_data "cloudstack_service_offering" {
    defaults = { id = "offering-small" }
  }
}

variables {
  api_key                 = "test"
  secret_key              = "test"
  name_prefix             = "32235033"
  ssh_public_key          = "ssh-ed25519 AAAATEST test"
  ssh_private_key_path    = "tests/dummy_key.txt"
  console_password        = "aaaaaaaaaaaa"
  db_admin_password       = "aaaaaaaaaaaaaaaa"
  db_app_password         = "aaaaaaaaaaaaaaaa"
  db_replication_password = "aaaaaaaaaaaaaaaa"
  db_monitor_password     = "aaaaaaaaaaaaaaaa"
  cache_password          = "aaaaaaaaaaaaaaaa"
  grafana_admin_password  = "aaaaaaaaaaaaaaaa"
  pii_encryption_key      = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  session_secret          = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  pg_api_key              = "aaaaaaaaaaaaaaaaaaaaaaaa"
  backup_passphrase       = "aaaaaaaaaaaaaaaaaaaaaaaa"
  # terraform test 는 terraform.tfvars 도 읽는다. 시나리오 개선 뒤 실제 값과 무관하게
  # 기본(개선 전) 설계를 검증하도록 시나리오 스위치를 고정한다 (각 run 에서 필요한 것만 덮어씀).
  strict_egress         = false
  auto_failover         = false
  compliance_hardening  = false
  app_cache_enabled     = true
  app_read_from_standby = true
  dev_ssh_public_key    = ""
}

run "default_topology" {
  command = plan

  assert {
    condition     = length(cloudstack_instance.node) == 6
    error_message = "VM 6대 (app 2, data 3, mon 1) = 학생 쿼터 6 vCPU"
  }
  assert {
    condition     = alltrue([for k, v in cloudstack_instance.node : v.expunge])
    error_message = "모든 VM 은 expunge = true"
  }
  assert {
    condition     = cloudstack_instance.node["data-3"].ip_address == "172.29.9.23" && cloudstack_instance.node["app-2"].ip_address == "172.29.9.12"
    error_message = "고정 사설 IP 배치가 설계와 다르다"
  }
  assert {
    condition     = alltrue([for r in cloudstack_firewall.admin.rule : !contains(r.cidr_list, "0.0.0.0/0")]) && alltrue([for r in cloudstack_firewall.service.rule : !contains(r.cidr_list, "0.0.0.0/0")])
    error_message = "방화벽이 0.0.0.0/0 에 열려 있다"
  }
  assert {
    condition     = alltrue([for r in cloudstack_firewall.service.rule : length(r.ports) == 1 && contains(r.ports, "443")])
    error_message = "서비스는 HTTPS 443 만 연다 (평문 80 금지)"
  }
  assert {
    # forward set 원소에는 apply 후에야 정해지는 값(uuid 등)이 있어 plan 에서 직접 셀 수 없다.
    # 대신 forward 블록을 만드는 입력(노드별 SSH 6 + mon 대시보드 3)을 센다.
    condition     = length(local.nodes) == 6 && length(local.admin_ports) == 3
    error_message = "포트포워딩은 SSH 6개 + 대시보드 3개"
  }
  assert {
    condition     = cloudstack_loadbalancer_rule.api.public_port == 443 && cloudstack_loadbalancer_rule.api.private_port == 8443
    error_message = "LB 는 443 -> 8443 (TLS 통과)"
  }
  assert {
    condition     = anytrue([for r in cloudstack_egress_firewall.main.rule : contains(tolist(coalesce(r.ports, [])), "1-65535")])
    error_message = "기본(MVP) egress 는 TCP 전체 포트"
  }
  assert {
    condition     = strcontains(local.node_env["data-2"], "PEER_IPS=172.29.9.21,172.29.9.23") && strcontains(local.node_env["data-1"], "INITIAL_ROLE=primary")
    error_message = "DB 노드는 나머지 두 노드를 peer 로 안다"
  }
  assert {
    condition     = !strcontains(local.node_env["app-1"], "POSTGRES_PASSWORD") && !strcontains(local.node_env["app-1"], "REPLICATION_PASSWORD") && !strcontains(local.node_env["mon"], "PII_ENCRYPTION_KEY")
    error_message = "시크릿 분리: app 에는 DB 관리자·복제 비밀번호가, mon 에는 개인정보 키가 없어야 한다"
  }
  assert {
    condition     = strcontains(local.node_env["mon"], "AUTO_FAILOVER=false") && strcontains(local.node_env["app-1"], "COMPLIANCE=false")
    error_message = "기본값: 수동 승격, S3 개선 전"
  }
}

run "s4_strict_egress" {
  command = plan
  variables {
    strict_egress = true
  }
  assert {
    condition     = alltrue([for r in cloudstack_egress_firewall.main.rule : !contains(tolist(coalesce(r.ports, [])), "1-65535")])
    error_message = "strict_egress 면 넓은 포트 범위가 없어야 한다"
  }
  assert {
    # rule set 의 원소 수는 plan 에서 알 수 없으므로, 의도(ICMP 규칙 없음, UDP·TCP 만)를 직접 검사한다
    condition     = alltrue([for r in cloudstack_egress_firewall.main.rule : contains(["udp", "tcp"], r.protocol)])
    error_message = "strict_egress 면 ICMP 규칙도 없앤다 (UDP 1 + TCP 1)"
  }
}

run "s1_auto_failover" {
  command = plan
  variables {
    auto_failover = true
  }
  assert {
    condition     = strcontains(local.node_env["mon"], "AUTO_FAILOVER=true")
    error_message = "auto_failover 가 mon env 에 반영돼야 한다"
  }
}

run "s3_compliance" {
  command = plan
  variables {
    compliance_hardening = true
    dev_ssh_public_key   = "ssh-ed25519 AAAADEV dev"
  }
  assert {
    condition     = strcontains(local.node_env["data-1"], "COMPLIANCE=true")
    error_message = "compliance_hardening 이 모든 노드 env 에 반영돼야 한다"
  }
}

run "s3_requires_dev_key" {
  command = plan
  variables {
    compliance_hardening = true
    # terraform test 는 terraform.tfvars 도 읽으므로, 실제 dev 키가 채워져 있어도 '키 없음'을 재현하도록 비운다
    dev_ssh_public_key = ""
  }
  expect_failures = [cloudstack_instance.node]
}

run "reject_world_open_admin" {
  command = plan
  variables {
    admin_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.admin_cidrs]
}

run "reject_quota_overflow" {
  command = plan
  variables {
    app_count = 3
  }
  expect_failures = [var.app_count]
}

run "reject_weak_secret" {
  command = plan
  variables {
    pii_encryption_key = "short"
  }
  expect_failures = [var.pii_encryption_key]
}
