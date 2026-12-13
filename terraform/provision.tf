# ---------------------------------------------------------------------------
# 서버 안 구성: 관리 IP 의 포트포워딩으로 각 VM 에 SSH 접속해 deploy/ 스크립트를 실행한다.
# terraform_data 는 Terraform 내장 자원이라 추가 provider 가 필요 없다.
# 배포 파일(deploy/, app/)이나 환경 값이 바뀌면 VM 교체 없이 해당 노드만 다시 구성한다.
# ---------------------------------------------------------------------------
resource "terraform_data" "provision" {
  for_each = local.nodes

  triggers_replace = {
    instance_id = cloudstack_instance.node[each.key].id
    files_hash  = local.role_files_hash[each.value.role]
    env_hash    = sha1(local.node_env[each.key])
  }

  connection {
    type        = "ssh"
    host        = cloudstack_ipaddress.admin.ip_address
    port        = each.value.ssh_port
    user        = "ubuntu"
    private_key = file(pathexpand(var.ssh_private_key_path))
    timeout     = "10m"
  }

  provisioner "remote-exec" {
    inline = [
      "cloud-init status --wait >/dev/null 2>&1 || true",
      "rm -rf /tmp/yoe && mkdir -p /tmp/yoe/deploy /tmp/yoe/app",
    ]
  }

  provisioner "file" {
    source      = "${local.deploy_dir}/"
    destination = "/tmp/yoe/deploy"
  }

  provisioner "file" {
    source      = "${local.app_dir}/"
    destination = "/tmp/yoe/app"
  }

  provisioner "file" {
    content     = "${local.node_env[each.key]}\n"
    destination = "/tmp/yoe/node.env"
  }

  provisioner "remote-exec" {
    # inline 은 한 스크립트로 이어 실행되고 마지막 명령의 종료 코드만 판정된다.
    # 설치 실패를 apply 실패로 올리되, 비밀값이 든 /tmp/yoe 는 성공·실패와 관계없이 지운다.
    inline = [
      "sudo bash /tmp/yoe/deploy/common/install.sh ${each.value.role} 2>&1 | sudo tee /var/log/yoe-provision.log | tail -n 30",
      "rc=0; test \"$(sudo cat /var/lib/yoe/provision.status)\" = ok || rc=1",
      "rm -rf /tmp/yoe",
      "exit $rc",
    ]
  }

  depends_on = [
    cloudstack_egress_firewall.main,
    cloudstack_firewall.admin,
    cloudstack_port_forward.admin,
  ]
}
