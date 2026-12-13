#!/usr/bin/env python3
"""측정 결과로 리포트용 그래프를 만든다 (docs/img/chart-*.png).
- 부하 회차 비교: evidence/load/*/brief.json, prom_snapshot.json
- 시나리오: scenarios/*/runs/*/k6/per_second.csv + timeline.csv (초별 요청·실패·p95 와 사건 표시)
필요: matplotlib. 사용법: python3 measure/make_charts.py
"""
import csv
import json
from datetime import datetime
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib import font_manager  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
IMG = ROOT / "docs" / "img"
IMG.mkdir(parents=True, exist_ok=True)
for f in font_manager.findSystemFonts():
    if "NotoSansCJK" in f or "NanumGothic" in f or "malgun" in f.lower():
        font_manager.fontManager.addfont(f)
        plt.rcParams["font.family"] = font_manager.FontProperties(fname=f).get_name()
        break
plt.rcParams["axes.unicode_minus"] = False
BLUE, RED, GRAY, GREEN = "#1f5fbf", "#c0392b", "#98a2b3", "#14804a"


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def load_runs():
    runs = []
    for d in sorted((ROOT / "evidence" / "load").glob("*")):
        b = d / "brief.json"
        if b.exists():
            brief = json.loads(b.read_text(encoding="utf-8"))
            snap = d / "prom_snapshot.json"
            cpu = {}
            if snap.exists():
                cpu = {h: v.get("max") for h, v in json.loads(snap.read_text(encoding="utf-8"))["per_host"].get("cpu", {}).items()}
            runs.append((d.name.split("-", 1)[1], brief, cpu))
    if not runs:
        return
    labels = [r[0] for r in runs]
    fig, ax = plt.subplots(1, 2, figsize=(11, 3.8))
    ax[0].bar(labels, [r[1].get("rps") or 0 for r in runs], color=BLUE)
    ax[0].set_title("평균 처리량 (RPS)")
    x = range(len(runs))
    ax[1].plot(x, [r[1].get("read_p95_ms") or 0 for r in runs], "o-", color=BLUE, label="조회 p95")
    ax[1].plot(x, [r[1].get("pay_p95_ms") or 0 for r in runs], "s-", color=RED, label="결제 p95")
    ax[1].axhline(300, ls="--", color=GRAY, lw=1)
    ax[1].set_xticks(list(x), labels)
    ax[1].set_title("응답 시간 p95 (ms)")
    ax[1].legend()
    for a in ax:
        a.tick_params(axis="x", rotation=20)
    fig.tight_layout()
    fig.savefig(IMG / "chart-load-compare.png", dpi=150)
    hosts = sorted({h for r in runs for h in r[2]})
    if hosts:
        fig, a = plt.subplots(figsize=(11, 3.6))
        w = 0.8 / len(hosts)
        for i, h in enumerate(hosts):
            a.bar([j + i * w for j in x], [(r[2].get(h) or 0) * 100 for r in runs], w, label=h)
        a.set_xticks([j + 0.4 - w / 2 for j in x], labels)
        a.set_ylabel("CPU 최대 (%)")
        a.set_title("회차별 노드 CPU 최대 — 먼저 100%에 닿는 노드가 병목")
        a.legend(ncol=len(hosts), fontsize=8)
        fig.tight_layout()
        fig.savefig(IMG / "chart-load-cpu.png", dpi=150)
    print("load charts:", labels)


def scenario_runs():
    for run in sorted(ROOT.glob("scenarios/*/runs/*")):
        ps = run / "k6" / "per_second.csv"
        if not ps.exists():
            continue
        rows = list(csv.DictReader(open(ps, encoding="utf-8")))
        t0 = int(rows[0]["epoch"])
        t = [int(r["epoch"]) - t0 for r in rows]
        req = [int(r["requests"]) for r in rows]
        fail = [int(r["failed"]) for r in rows]
        p95 = [float(r["p95_ms"]) if r["p95_ms"] not in ("", "None") else None for r in rows]
        fig, (a1, a2) = plt.subplots(2, 1, figsize=(11, 5), sharex=True)
        a1.plot(t, req, color=BLUE, lw=1, label="요청/초")
        a1.fill_between(t, fail, color=RED, alpha=0.6, label="실패/초")
        a1.legend(loc="upper right")
        a2.plot(t, [v if v is not None else float("nan") for v in p95], color=GREEN, lw=1)
        a2.set_yscale("log")
        a2.set_ylabel("p95 (ms, log)")
        a2.set_xlabel("부하 시작 후 경과 (s)")
        events = list(csv.DictReader(open(run / "timeline.csv", encoding="utf-8")))
        for e in events:
            if e["event"] in ("load_start", "load_end", "precheck"):
                continue
            x = ts(e["ts_utc"]) - t0
            if 0 <= x <= t[-1]:
                for a in (a1, a2):
                    a.axvline(x, color=GRAY, ls=":", lw=1)
                a1.text(x + 0.3, max(req) * 0.98, e["event"], rotation=90, fontsize=7, va="top")
        name = f"chart-{run.parent.parent.name.split('-')[0]}-{run.name.split('-', 1)[1]}"
        a1.set_title(f"{run.parent.parent.name} / {run.name}")
        fig.tight_layout()
        fig.savefig(IMG / f"{name}.png", dpi=150)
        print("scenario chart:", name)


if __name__ == "__main__":
    load_runs()
    scenario_runs()
