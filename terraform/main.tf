# ---------------------------------------------------------------------------
# VM: app-N, data-1, data-2, mon
# cloud-init 은 계정과 SSH 키만 설정한다. 패키지 설치와 서비스 구성은
# Egress 규칙이 생긴 뒤 provision.tf 의 terraform_data 가 한다.
# ---------------------------------------------------------------------------
resource "cloudstack_instance" "node" {
  for_each = local.nodes

  name             = "${each.key}-${var.name_prefix}"
  display_name     = "${each.key}-${var.name_prefix}"
  service_offering = each.value.offering
  network_id       = cloudstack_network.main.id
  ip_address       = each.value.ip
  template         = data.cloudstack_template.ubuntu.id
  zone             = data.cloudstack_zone.this.name
  root_disk_size   = var.root_disk_size
  expunge          = true
  tags             = local.instance_tags[each.key]

  lifecycle {
    precondition {
      condition     = !var.compliance_hardening || can(regex("^ssh-", var.dev_ssh_public_key))
      error_message = "compliance_hardening = true 이면 dev_ssh_public_key 를 넣어야 한다."
    }
  }

  user_data = templatefile("${path.module}/templates/cloud-init.tftpl", {
    hostname         = "${each.key}-${var.name_prefix}"
    ssh_public_key   = var.ssh_public_key
    console_password = var.console_password
  })
}
