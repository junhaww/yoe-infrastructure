# 이미 있는 값을 이름으로 조회한다 (조회 전용, 인프라를 바꾸지 않는다)
data "cloudstack_zone" "this" {
  filter {
    name  = "name"
    value = var.zone_name
  }
}

data "cloudstack_template" "ubuntu" {
  template_filter = "featured"

  # 정규식이다. 앵커(^$)가 없으면 Ubuntu_24.04_VSCode 같은 다른 템플릿이 걸린다.
  filter {
    name  = "name"
    value = var.template_regex
  }
}

data "cloudstack_service_offering" "app" {
  filter {
    name  = "name"
    value = var.app_offering
  }
}

data "cloudstack_service_offering" "data" {
  filter {
    name  = "name"
    value = var.data_offering
  }
}

data "cloudstack_service_offering" "mon" {
  filter {
    name  = "name"
    value = var.mon_offering
  }
}
