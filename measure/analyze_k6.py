#!/usr/bin/env python3
"""k6 CSV 결과를 초 단위로 집계해 장애 구간(오류가 난 구간)과 단계별 지연을 계산한다.

사용법:
  python3 analyze_k6.py <k6.csv> [--inject 2026-12-13T03:00:05.123Z] [--recover-mark ...] [--out DIR]

산출물 (DIR):
  per_second.csv  : 초별 요청 수, 실패 수, p95(ms)
  analysis.json   : 장애 시작/끝, 오류 구간 길이, 실패 건수, 단계별(주입 전/장애 중/복구 후) p95
  analysis.md     : 리포트에 붙일 표
표준 라이브러리만 쓴다 (PC 에서 docker python 이미지로도 바로 돈다).
"""
import argparse
import csv
import json
import math
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path


def parse_iso(s: str) -> float:
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def iso(ts: float | None) -> str | None:
    if ts is None:
        return None
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def pct(values, q):
    if not values:
        return None
    v = sorted(values)
    k = max(0, min(len(v) - 1, math.ceil(q * len(v)) - 1))
    return round(v[k], 2)


def to_seconds(raw: str) -> float:
    t = float(raw)
    # unix(초) / unix_milli / unix_micro / unix_nano 모두 받는다
    for div in (1, 1e3, 1e6, 1e9):
        if t / div < 1e11:
            return t / div
    return t


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("csv")
    ap.add_argument("--inject", help="장애 주입 시각 (ISO8601 UTC)")
    ap.add_argument("--out", default=".")
    args = ap.parse_args()

    per_sec = defaultdict(lambda: {"req": 0, "fail": 0, "dur": []})
    durations = []  # (ts, ms)
    fails = []      # ts
    with open(args.csv, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            name = row["metric_name"]
            if name not in ("http_req_failed", "http_req_duration"):
                continue
            ts = to_seconds(row["timestamp"])
            sec = int(ts)
            if name == "http_req_failed":
                per_sec[sec]["req"] += 1
                if float(row["metric_value"]) >= 1:
                    per_sec[sec]["fail"] += 1
                    fails.append(ts)
            else:
                ms = float(row["metric_value"])
                per_sec[sec]["dur"].append(ms)
                durations.append((ts, ms))

    if not per_sec:
        raise SystemExit("CSV 에 http 지표가 없다")
    secs = sorted(per_sec)
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "per_second.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["second_utc", "epoch", "requests", "failed", "p95_ms"])
        for s in range(secs[0], secs[-1] + 1):
            d = per_sec.get(s, {"req": 0, "fail": 0, "dur": []})
            w.writerow([iso(s), s, d["req"], d["fail"], pct(d["dur"], 0.95)])

    inject = parse_iso(args.inject) if args.inject else None
    after = [t for t in fails if inject is None or t >= inject]
    first_fail = min(after) if after else None
    last_fail = max(after) if after else None
    total = sum(d["req"] for d in per_sec.values())
    failed = sum(d["fail"] for d in per_sec.values())

    def phase(lo, hi):
        vals = [ms for t, ms in durations if (lo is None or t >= lo) and (hi is None or t < hi)]
        return {"requests": len(vals), "p50_ms": pct(vals, 0.5), "p95_ms": pct(vals, 0.95), "p99_ms": pct(vals, 0.99)}

    result = {
        "test_start_utc": iso(secs[0]), "test_end_utc": iso(secs[-1] + 1),
        "requests": total, "failed": failed, "error_rate": round(failed / total, 6) if total else None,
        "availability_during_test": round(1 - failed / total, 6) if total else None,
        "inject_utc": iso(inject),
        "first_failure_utc": iso(first_fail), "last_failure_utc": iso(last_fail),
        "detect_gap_s": round(first_fail - inject, 2) if (first_fail and inject) else None,
        "error_window_s": round(last_fail - first_fail, 2) if first_fail else 0.0,
        "impact_from_inject_s": round(last_fail - inject, 2) if (last_fail and inject) else None,
        "failed_after_inject": len(after),
        "phase_before": phase(None, inject) if inject else None,
        "phase_during": phase(first_fail, last_fail + 1) if first_fail else None,
        "phase_after": phase((last_fail + 1) if last_fail else inject, None) if inject else None,
        "overall": phase(None, None),
    }
    (out / "analysis.json").write_text(json.dumps(result, indent=2, ensure_ascii=False), encoding="utf-8")

    def fmt(v):
        return "-" if v is None else v

    md = [
        "| 항목 | 값 |", "|---|---|",
        f"| 시험 구간 (UTC) | {result['test_start_utc']} ~ {result['test_end_utc']} |",
        f"| 전체 요청 / 실패 | {total} / {failed} (오류율 {fmt(result['error_rate'])}) |",
        f"| 시험 중 가용성 | {fmt(result['availability_during_test'])} |",
        f"| 장애 주입 | {fmt(result['inject_utc'])} |",
        f"| 첫 실패 / 마지막 실패 | {fmt(result['first_failure_utc'])} / {fmt(result['last_failure_utc'])} |",
        f"| 오류 구간 길이 | {fmt(result['error_window_s'])} s |",
        f"| 주입부터 마지막 실패까지 (사용자 영향 시간) | {fmt(result['impact_from_inject_s'])} s |",
    ]
    for label, key in (("주입 전", "phase_before"), ("장애 중", "phase_during"), ("복구 후", "phase_after"), ("전체", "overall")):
        p = result.get(key)
        if p:
            md.append(f"| {label} p50 / p95 / p99 (ms) | {fmt(p['p50_ms'])} / {fmt(p['p95_ms'])} / {fmt(p['p99_ms'])} |")
    (out / "analysis.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print("\n".join(md))


if __name__ == "__main__":
    main()
