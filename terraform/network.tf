# ---------------------------------------------------------------------------
# 격리 네트워크: 학생별 사설 대역 + 전용 가상 라우터(VR)
# VR 이 Source NAT, 포트포워딩, 방화벽, Egress, 로드 밸런서를 맡는다.
# ---------------------------------------------------------------------------
resource "cloudstack_network" "main" {
  name             = "yoe-net-${var.name_prefix}"
  display_text     = "yoe isolated network"
  cidr             = var.network_cidr
  gateway          = local.gateway
  network_offering = var.network_offering
  zone             = data.cloudstack_zone.this.name
  tags             = var.common_tags
}

# 서비스용 공용 IP (사용자 트래픽 → LB) 와 관리용 공용 IP (SSH, 대시보드) 를 분리한다.
resource "cloudstack_ipaddress" "service" {
  network_id = cloudstack_network.main.id
  tags       = merge(var.common_tags, { purpose = "service" })

  # VR 은 첫 VM 이 배포될 때 만들어지므로 VM 다음에 IP 를 붙인다 (1주차 콘솔 절차와 같은 순서)
  depends_on = [cloudstack_instance.node]
}

resource "cloudstack_ipaddress" "admin" {
  network_id = cloudstack_network.main.id
  tags       = merge(var.common_tags, { purpose = "admin" })

  depends_on = [cloudstack_instance.node]
}

# ---------------------------------------------------------------------------
# 로드 밸런서 (VR 내장 HAProxy, TCP 통과). 443 → app:8443, TLS 는 앱이 종료한다
# ---------------------------------------------------------------------------
resource "cloudstack_loadbalancer_rule" "api" {
  name          = "yoe-api-${var.name_prefix}"
  description   = "public 443 -> app 8443 (tls passthrough)"
  ip_address_id = cloudstack_ipaddress.service.id
  network_id    = cloudstack_network.main.id
  algorithm     = "leastconn"
  public_port   = 443
  private_port  = 8443
  member_ids    = [for k in sort(keys(local.app_nodes)) : cloudstack_instance.node[k].id]
}

# ---------------------------------------------------------------------------
# 인바운드 방화벽: 두 공용 IP 모두 VPN 대역만 허용한다
# ---------------------------------------------------------------------------
resource "cloudstack_firewall" "service" {
  ip_address_id = cloudstack_ipaddress.service.id

  rule {
    cidr_list = var.service_cidrs
    protocol  = "tcp"
    ports     = ["443"]
  }
}

resource "cloudstack_firewall" "admin" {
  ip_address_id = cloudstack_ipaddress.admin.id

  rule {
    cidr_list = var.admin_cidrs
    protocol  = "tcp"
    ports = concat(
      [for k in sort(keys(local.nodes)) : tostring(local.nodes[k].ssh_port)],
      [for p in values(local.admin_ports) : tostring(p)],
    )
  }
}

# ---------------------------------------------------------------------------
# 관리 경로: 관리 IP 의 포트를 각 VM 의 SSH 와 모니터링 UI 로 전달
# ---------------------------------------------------------------------------
resource "cloudstack_port_forward" "admin" {
  ip_address_id = cloudstack_ipaddress.admin.id

  dynamic "forward" {
    for_each = local.nodes
    content {
      protocol           = "tcp"
      private_port       = 22
      public_port        = forward.value.ssh_port
      virtual_machine_id = cloudstack_instance.node[forward.key].id
    }
  }

  dynamic "forward" {
    for_each = local.admin_ports
    content {
      protocol           = "tcp"
      private_port       = forward.value
      public_port        = forward.value
      virtual_machine_id = cloudstack_instance.node["mon"].id
    }
  }
}

# ---------------------------------------------------------------------------
# Egress: 격리 네트워크 기본 정책은 Deny 다. 필요한 것만 연다.
# strict_egress = false : MVP 단계 (TCP 전체 포트 허용)  → S4 에서 문제로 드러남
# strict_egress = true  : DNS, HTTP, HTTPS, NTP 만 허용 → S4 개선
# ---------------------------------------------------------------------------
resource "cloudstack_egress_firewall" "main" {
  network_id = cloudstack_network.main.id

  rule {
    cidr_list = [var.network_cidr]
    protocol  = "udp"
    ports     = ["53", "123"]
  }

  rule {
    cidr_list = [var.network_cidr]
    protocol  = "tcp"
    ports     = var.strict_egress ? ["53", "80", "443"] : ["1-65535"]
  }

  dynamic "rule" {
    for_each = var.strict_egress ? [] : [1]
    content {
      cidr_list = [var.network_cidr]
      protocol  = "icmp"
      icmp_type = -1
      icmp_code = -1
    }
  }

  depends_on = [cloudstack_instance.node]
}
