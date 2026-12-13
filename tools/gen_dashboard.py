#!/usr/bin/env python3
"""Grafana 대시보드 JSON 생성기 → deploy/mon/grafana/dashboards/yoe-overview.json"""
import json
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "deploy/mon/grafana/dashboards/yoe-overview.json"
G, Y, R = "green", "#EAB839", "red"
panels = []


def panel(title, exprs, x, y, w=8, h=7, unit="short", typ="timeseries", legend=None, thresholds=None,
          mappings=None, decimals=None):
    p = {"id": len(panels) + 1, "type": typ, "title": title, "gridPos": {"x": x, "y": y, "w": w, "h": h},
         "datasource": {"type": "prometheus", "uid": "prom"},
         "targets": [{"refId": chr(65 + i), "expr": e, "legendFormat": (legend[i] if legend else "")}
                     for i, e in enumerate(exprs)],
         "fieldConfig": {"defaults": {"unit": unit}, "overrides": []}, "options": {}}
    if decimals is not None:
        p["fieldConfig"]["defaults"]["decimals"] = decimals
    if thresholds:
        p["fieldConfig"]["defaults"]["thresholds"] = {"mode": "absolute", "steps": thresholds}
    if mappings:
        p["fieldConfig"]["defaults"]["mappings"] = mappings
    if typ == "stat":
        p["options"] = {"reduceOptions": {"calcs": ["lastNotNull"]}, "colorMode": "background",
                        "graphMode": "none", "textMode": "value_and_name"}
    else:
        p["options"] = {"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi"}}
    panels.append(p)


row = 0
panel("결제 API 성공률 (5xx 아님, 5m)", ["1 - yoe:pay_error_ratio:rate5m"], 0, row, 6, 4, "percentunit", "stat",
      thresholds=[{"color": R, "value": None}, {"color": Y, "value": 0.99}, {"color": G, "value": 0.999}], decimals=3)
panel("동기 standby 수 (0 = 결제 중단)", ["max(yoe_pg_sync_standby_count)"], 6, row, 6, 4, "short", "stat",
      thresholds=[{"color": R, "value": None}, {"color": Y, "value": 1}, {"color": G, "value": 2}])
panel("주문당 최대 승인 수 (1 초과 = 중복 결제)", ["max(yoe_mockpg_max_approvals_per_order)"], 12, row, 6, 4, "short",
      "stat", thresholds=[{"color": G, "value": None}, {"color": R, "value": 2}])
panel("마지막 백업 이후 (RPO 상한)", ["time() - yoe_backup_last_success_timestamp_seconds"], 18, row, 6, 4, "s", "stat",
      thresholds=[{"color": G, "value": None}, {"color": Y, "value": 600}, {"color": R, "value": 900}])
row += 4
panel("DB 역할", ["yoe_pg_is_primary"], 0, row, 8, 4, "short", "stat", legend=["{{node}}"],
      mappings=[{"type": "value", "options": {"1": {"text": "PRIMARY", "color": "blue"},
                                              "0": {"text": "standby/down", "color": "gray"}}}])
panel("DB 노드 응답", ["yoe_pg_up"], 8, row, 8, 4, "short", "stat", legend=["{{node}}"],
      mappings=[{"type": "value", "options": {"1": {"text": "UP", "color": G}, "0": {"text": "DOWN", "color": R}}}])
panel("조회 p95 / 결제 p95", ["yoe:latency_p95:read", "yoe:latency_p95:pay"], 16, row, 8, 4, "s", "stat",
      legend=["조회", "결제"])
row += 4
panel("결제 처리 결과", ['sum by (result) (rate(yoe_payments_total[1m]))'], 0, row, 8, 8, "ops", legend=["{{result}}"])
panel("상태코드별 RPS", ['sum by (status) (rate(yoe_http_requests_total{route=~"/api/.*"}[1m]))'], 8, row, 8, 8,
      "reqps", legend=["{{status}}"])
panel("인스턴스별 RPS", ['sum by (host) (rate(yoe_http_requests_total{route=~"/api/.*"}[1m]))'], 16, row, 8, 8,
      "reqps", legend=["{{host}}"])
row += 8
panel("응답 시간 p95 (경로별)", ['histogram_quantile(0.95, sum by (le, route) (rate(yoe_http_request_duration_seconds_bucket{route=~"/api/.*"}[1m])))'],
      0, row, 12, 8, "s", legend=["{{route}}"])
panel("모의 PG 요청 결과", ['sum by (result) (rate(yoe_mockpg_requests_total[1m]))'], 12, row, 6, 8, "ops",
      legend=["{{result}}"])
panel("대사 작업 처리", ['sum by (result) (increase(yoe_reconcile_total[5m]))'], 18, row, 6, 8, "short",
      legend=["{{result}}"])
row += 8
panel("CPU 사용률 (노드별)", ['1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[1m]))'], 0, row, 8, 8,
      "percentunit", legend=["{{host}}"])
panel("메모리 사용률 (노드별)", ["1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes"], 8, row, 8, 8,
      "percentunit", legend=["{{host}}"])
panel("복제 지연 (bytes) / 캐시 적중률", ["yoe_pg_replay_lag_bytes", "yoe:cache_hit_ratio:rate1m"], 16, row, 8, 8,
      "short", legend=["lag bytes", "cache hit"])
row += 8
panel("로그인 결과 / 접근 기록 실패", ['sum by (result) (rate(yoe_login_total[1m]))',
                                 'sum(rate(yoe_audit_write_failures_total[1m]))'], 0, row, 8, 7, "ops",
      legend=["login {{result}}", "audit fail"])
panel("허용 목록 밖 아웃바운드 연결 (S4)", ['yoe_egress_unexpected_connections{dst!="none"}'], 8, row, 8, 7, "short",
      legend=["{{host}} → {{dst}}"])
panel("호스트 방화벽 아웃바운드 차단 (S4)", ["increase(yoe_egress_ufw_blocked_total[1m])"], 16, row, 8, 7, "short",
      legend=["{{host}}"])
row += 7
panels.append({"id": len(panels) + 1, "type": "table", "title": "현재 경보 (Prometheus ALERTS)",
               "gridPos": {"x": 0, "y": row, "w": 24, "h": 7}, "datasource": {"type": "prometheus", "uid": "prom"},
               "targets": [{"refId": "A", "expr": 'ALERTS{alertstate="firing"}', "format": "table", "instant": True}],
               "options": {"showHeader": True},
               "transformations": [{"id": "organize", "options": {"excludeByName": {
                   "Time": True, "Value": True, "__name__": True, "alertstate": True}}}]})

dash = {"uid": "yoe-overview", "title": "YoE Overview", "tags": ["yoe"], "timezone": "browser", "schemaVersion": 39,
        "refresh": "5s", "time": {"from": "now-30m", "to": "now"}, "panels": panels, "editable": True}
OUT.parent.mkdir(parents=True, exist_ok=True)
for old in OUT.parent.glob("*.json"):
    old.unlink()
OUT.write_text(json.dumps(dash, ensure_ascii=False, indent=1), encoding="utf-8")
print(OUT, len(panels), "panels")
