output "service_url" {
  description = "서비스 주소 (VPN 연결 후 접속)"
  value       = "https://${cloudstack_ipaddress.service.ip_address}"
}

output "service_ip" {
  description = "서비스용 공용 IP"
  value       = cloudstack_ipaddress.service.ip_address
}

output "admin_ip" {
  description = "관리용 공용 IP (SSH 포트포워딩, Grafana, Prometheus)"
  value       = cloudstack_ipaddress.admin.ip_address
}

output "grafana_url" {
  description = "Grafana 대시보드 (VPN 연결 후, admin / grafana_admin_password)"
  value       = "http://${cloudstack_ipaddress.admin.ip_address}:3000"
}

output "prometheus_url" {
  description = "Prometheus UI (VPN 연결 후)"
  value       = "http://${cloudstack_ipaddress.admin.ip_address}:9090"
}

output "nodes" {
  description = "노드별 사설 IP 와 SSH 포트"
  value = {
    for k, n in local.nodes : k => {
      role       = n.role
      private_ip = n.ip
      ssh        = "ssh -p ${n.ssh_port} ubuntu@${cloudstack_ipaddress.admin.ip_address}"
    }
  }
}

output "ssh_config" {
  description = "ops/ssh_config 로 저장해 scenarios 스크립트가 쓴다: terraform output -raw ssh_config > ../ops/ssh_config"
  value = join("\n", concat(
    [for k in sort(keys(local.nodes)) : <<-EOT
      Host ${k}
        HostName ${cloudstack_ipaddress.admin.ip_address}
        Port ${local.nodes[k].ssh_port}
        User ubuntu
        IdentityFile ${var.ssh_private_key_path}
        StrictHostKeyChecking accept-new
        ConnectTimeout 5
      EOT
    ],
  ))
}

output "lab_env" {
  description = "ops/lab.env 로 저장해 측정 스크립트가 쓴다: terraform output -raw lab_env > ../ops/lab.env"
  value = join("\n", [
    "SERVICE_IP=${cloudstack_ipaddress.service.ip_address}",
    "ADMIN_IP=${cloudstack_ipaddress.admin.ip_address}",
    "PROM_URL=http://${cloudstack_ipaddress.admin.ip_address}:9090",
    "APP_NODES=\"${join(" ", sort(keys(local.app_nodes)))}\"",
    "DATA_NODES=\"${join(" ", sort(keys(local.data_nodes)))}\"",
    "",
  ])
}
