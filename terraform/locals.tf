locals {
  # 노드 목록. 사설 IP 를 고정해 두면 설정 파일 사이의 순환 의존 없이 주소를 미리 쓸 수 있다.
  app_nodes = {
    for i in range(var.app_count) : "app-${i + 1}" => {
      role     = "app"
      ip       = cidrhost(var.network_cidr, 11 + i)
      ssh_port = 2201 + i
      offering = data.cloudstack_service_offering.app.id
    }
  }

  # DB 3대: primary 1 + 동기 standby 후보 2 (ANY 1). 1대가 죽어도 무손실 커밋을 유지한다.
  data_nodes = {
    for i in range(3) : "data-${i + 1}" => {
      role     = "data"
      ip       = cidrhost(var.network_cidr, 21 + i)
      ssh_port = 2221 + i
      offering = data.cloudstack_service_offering.data.id
    }
  }
  data_ips = [for k in sort(keys(local.data_nodes)) : local.data_nodes[k].ip]

  mon_nodes = {
    "mon" = {
      role     = "mon"
      ip       = cidrhost(var.network_cidr, 31)
      ssh_port = 2231
      offering = data.cloudstack_service_offering.mon.id
    }
  }

  nodes = merge(local.app_nodes, local.data_nodes, local.mon_nodes)

  gateway = cidrhost(var.network_cidr, 1)
  app_ips = [for k in sort(keys(local.app_nodes)) : local.app_nodes[k].ip]

  # 관리용 공용 IP 에 여는 포트 (모두 VPN 대역만 허용)
  admin_ports = {
    grafana      = 3000
    prometheus   = 9090
    alertmanager = 9093
  }

  # ---------------------------------------------------------------------------
  # 노드별 환경 파일 (provisioner 가 /etc/yoe/node.env 로 올린다)
  # 비밀번호는 validation 으로 [A-Za-z0-9_-] 만 허용하므로 따옴표 없이 써도 안전하다.
  # ---------------------------------------------------------------------------
  env_common = {
    NETWORK_CIDR  = var.network_cidr
    ADMIN_CIDRS   = join(",", var.admin_cidrs)
    STRICT_EGRESS = tostring(var.strict_egress)
    DATA1_IP      = local.data_nodes["data-1"].ip
    DATA_IPS      = join(",", local.data_ips)
    DATA_NODES    = join(",", sort(keys(local.data_nodes)))
    MON_IP        = local.mon_nodes["mon"].ip
    APP_IPS       = join(",", local.app_ips)
    GATEWAY_IP    = local.gateway
    COMPLIANCE    = tostring(var.compliance_hardening)
    # 공개키에는 공백이 있어 bash 로 읽는 env 파일에 그대로 쓰면 깨진다 → base64
    DEV_SSH_PUBLIC_KEY_B64 = base64encode(var.dev_ssh_public_key)
  }

  env_role = {
    app = {
      DB_APP_PASSWORD       = var.db_app_password
      CACHE_PASSWORD        = var.cache_password
      APP_CACHE_ENABLED     = tostring(var.app_cache_enabled)
      APP_READ_FROM_STANDBY = tostring(var.app_read_from_standby)
      PII_ENCRYPTION_KEY    = var.pii_encryption_key
      SESSION_SECRET        = var.session_secret
      PG_API_KEY            = var.pg_api_key
      PG_URL                = "http://${local.mon_nodes["mon"].ip}:9400"
    }
    data = {
      POSTGRES_PASSWORD    = var.db_admin_password
      DB_APP_PASSWORD      = var.db_app_password
      REPLICATION_PASSWORD = var.db_replication_password
      DB_MONITOR_PASSWORD  = var.db_monitor_password
      CACHE_PASSWORD       = var.cache_password
    }
    mon = {
      DB_MONITOR_PASSWORD     = var.db_monitor_password
      GRAFANA_ADMIN_PASSWORD  = var.grafana_admin_password
      AUTO_FAILOVER           = tostring(var.auto_failover)
      BACKUP_INTERVAL_SECONDS = tostring(var.backup_interval_seconds)
      PG_API_KEY              = var.pg_api_key
      BACKUP_PASSPHRASE       = var.backup_passphrase
    }
  }

  env_node = {
    for k, n in local.data_nodes : k => {
      INITIAL_ROLE = k == "data-1" ? "primary" : "standby"
      PEER_IPS     = join(",", [for ip in local.data_ips : ip if ip != n.ip])
      RUN_CACHE    = k == "data-1" ? "true" : "false"
    }
  }

  node_env = {
    for k, n in local.nodes : k => join("\n", concat(
      ["ROLE=${n.role}", "NODE_NAME=${k}", "NODE_IP=${n.ip}"],
      [for ek, ev in local.env_common : "${ek}=${ev}"],
      [for ek, ev in local.env_role[n.role] : "${ek}=${ev}"],
      [for ek, ev in lookup(local.env_node, k, {}) : "${ek}=${ev}"],
    ))
  }

  # 배포 파일이 바뀌면 그 역할의 노드만 다시 구성한다 (VM 은 교체하지 않는다)
  deploy_dir = "${path.module}/../deploy"
  app_dir    = "${path.module}/../app"

  role_files_hash = {
    for role in ["app", "data", "mon"] : role => sha1(join("", concat(
      [sha1(var.dev_ssh_public_key)],
      [for f in sort(fileset(local.deploy_dir, "common/**")) : filesha1("${local.deploy_dir}/${f}")],
      [for f in sort(fileset(local.deploy_dir, "${role}/**")) : filesha1("${local.deploy_dir}/${f}")],
      role == "app" ? [for f in sort(fileset(local.app_dir, "**")) : filesha1("${local.app_dir}/${f}")] : [],
    )))
  }

  instance_tags = {
    for k, n in local.nodes : k => merge(var.common_tags, {
      role  = n.role
      node  = k
      owner = var.name_prefix
    })
  }
}
