#!/usr/bin/env python3
"""측정 구간의 Prometheus 지표를 모아 병목 분석용 표를 만든다.

사용법: python3 prom_snapshot.py --prom http://ADMIN_IP:9090 --start ISO --end ISO --out DIR
산출물: DIR/prom_snapshot.json, DIR/prom_snapshot.md, DIR/prom_series.csv (차트용 시계열)
"""
import argparse
import csv
import json
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path

SERIES = {
    "rps": 'sum(rate(yoe_http_requests_total{route=~"/api/.*"}[30s]))',
    "error_ratio": 'sum(rate(yoe_http_requests_total{route=~"/api/.*",status=~"5.."}[30s])) / clamp_min(sum(rate(yoe_http_requests_total{route=~"/api/.*"}[30s])),1e-9)',
    "p95_read_s": 'histogram_quantile(0.95, sum by (le) (rate(yoe_http_request_duration_seconds_bucket{method="GET",route=~"/api/products.*"}[30s])))',
    "p95_pay_s": 'histogram_quantile(0.95, sum by (le) (rate(yoe_http_request_duration_seconds_bucket{route="/api/orders/{oid}/pay"}[30s])))',
    "pg_sync_standbys": "max(yoe_pg_sync_standby_count)",
    "cache_hit_ratio": 'sum(rate(yoe_cache_requests_total{result="hit"}[30s])) / clamp_min(sum(rate(yoe_cache_requests_total{result=~"hit|miss"}[30s])),1e-9)',
    "pg_primary_count": "max(yoe_pg_primary_count)",
    "pg_standby_count": "max(yoe_pg_standby_count)",
}
PER_HOST = {
    "cpu": '1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[30s]))',
    "mem": "1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes",
    "rps_by_host": 'sum by (host) (rate(yoe_http_requests_total{route=~"/api/.*"}[30s]))',
    "pg_conns": "sum by (host) (pg_stat_activity_count)",
    "net_tx_Bps": 'sum by (host) (rate(node_network_transmit_bytes_total{device!~"lo|docker.*|veth.*"}[30s]))',
}


def ts(s: str) -> float:
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def query_range(prom: str, q: str, start: float, end: float, step: int = 5):
    url = f"{prom}/api/v1/query_range?" + urllib.parse.urlencode(
        {"query": q, "start": start, "end": end, "step": step})
    with urllib.request.urlopen(url, timeout=20) as r:
        data = json.load(r)
    return data["data"]["result"]


def stats(values):
    vals = [float(v) for _, v in values if v not in ("NaN", "+Inf", "-Inf")]
    if not vals:
        return {"avg": None, "max": None, "min": None}
    return {"avg": round(sum(vals) / len(vals), 4), "max": round(max(vals), 4), "min": round(min(vals), 4)}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--prom", required=True)
    ap.add_argument("--start", required=True)
    ap.add_argument("--end", required=True)
    ap.add_argument("--out", default=".")
    a = ap.parse_args()
    start, end = ts(a.start), ts(a.end)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    result = {"window": {"start": a.start, "end": a.end}, "series": {}, "per_host": {}}
    rows = []
    for name, q in SERIES.items():
        r = query_range(a.prom, q, start, end)
        vals = r[0]["values"] if r else []
        result["series"][name] = stats(vals)
        rows += [(name, "", t, v) for t, v in vals]
    for name, q in PER_HOST.items():
        result["per_host"][name] = {}
        for s in query_range(a.prom, q, start, end):
            host = s["metric"].get("host", s["metric"].get("instance", "?"))
            result["per_host"][name][host] = stats(s["values"])
            rows += [(name, host, t, v) for t, v in s["values"]]

    (out / "prom_snapshot.json").write_text(json.dumps(result, indent=2, ensure_ascii=False), encoding="utf-8")
    with open(out / "prom_series.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["metric", "host", "epoch", "value"])
        w.writerows(rows)

    md = ["| 지표 | 평균 | 최대 |", "|---|---|---|"]
    for k, v in result["series"].items():
        md.append(f"| {k} | {v['avg']} | {v['max']} |")
    md += ["", "| 호스트 | CPU 평균 | CPU 최대 | 메모리 최대 | RPS 평균 |", "|---|---|---|---|---|"]
    hosts = sorted(set(result["per_host"]["cpu"]) | set(result["per_host"]["mem"]))
    for h in hosts:
        c = result["per_host"]["cpu"].get(h, {})
        m = result["per_host"]["mem"].get(h, {})
        r = result["per_host"]["rps_by_host"].get(h, {})
        md.append(f"| {h} | {c.get('avg')} | {c.get('max')} | {m.get('max')} | {r.get('avg', '-')} |")
    (out / "prom_snapshot.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print("\n".join(md))


if __name__ == "__main__":
    main()
