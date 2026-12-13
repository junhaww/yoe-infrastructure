#!/usr/bin/env python3
"""시나리오 실행 디렉터리의 기록을 합쳐 분 단위 타임라인과 요약표를 만든다.

입력 (RUN_DIR): timeline.csv (스크립트 표시), failover.jsonl (DB 감시기), alerts.jsonl (경보),
               k6/analysis.json (사용자 관점 오류 구간), sink.jsonl (S4 유출 수신 기록, 있으면)
출력: RUN_DIR/summary.md
"""
import csv
import json
import sys
from datetime import datetime, timezone
from pathlib import Path


def t(s: str) -> float:
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def hhmmss(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%H:%M:%S.%f")[:-3]


def load_jsonl(p: Path):
    if not p.exists():
        return []
    out = []
    for line in p.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return out


def main(run_dir: str) -> None:
    rd = Path(run_dir)
    events = []
    with open(rd / "timeline.csv", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            events.append((t(r["ts_utc"]), r["actor"], r["event"], r["detail"]))
    if not events:
        raise SystemExit("timeline 이 비어 있다")
    start, end = events[0][0] - 5, events[-1][0] + 5
    inject = next((e[0] for e in events if e[2].startswith("inject")), events[0][0])

    for e in load_jsonl(rd / "failover.jsonl"):
        ts = t(e["ts"])
        if start <= ts <= end and e["event"] != "watchdog_start":
            detail = {k: v for k, v in e.items() if k not in ("ts", "event")}
            events.append((ts, "auto", f"watchdog:{e['event']}", json.dumps(detail, ensure_ascii=False)))
    for a in load_jsonl(rd / "alerts.jsonl"):
        ts = t(a["received_at"])
        if start <= ts <= end:
            events.append((ts, "auto", f"alert:{a['status']}:{a['alertname']}", a.get("summary") or ""))
    sink = [s for s in load_jsonl(rd / "sink.jsonl") if start <= t(s["ts"]) <= end]
    if sink:
        events.append((t(sink[0]["ts"]), "attacker", "exfil:first_received", f"{sink[0].get('bytes')} bytes"))
        events.append((t(sink[-1]["ts"]), "attacker", "exfil:last_received", f"total {len(sink)} sends"))

    k6 = {}
    ap = rd / "k6" / "analysis.json"
    if ap.exists():
        k6 = json.loads(ap.read_text(encoding="utf-8"))
        if k6.get("first_failure_utc"):
            events.append((t(k6["first_failure_utc"]), "user", "user:first_error", "k6 첫 실패 요청"))
            events.append((t(k6["last_failure_utc"]), "user", "user:last_error", "k6 마지막 실패 요청"))

    events.sort(key=lambda e: e[0])
    md = [f"# 실행 요약: {rd.name}", "", "## 타임라인 (T+ 는 장애 주입 기준 초)", "",
          "| 시각 (UTC) | T+ (s) | 주체 | 사건 | 내용 |", "|---|---|---|---|---|"]
    for ts, actor, ev, detail in events:
        md.append(f"| {hhmmss(ts)} | {ts - inject:+.1f} | {actor} | {ev} | {detail.replace('|', '/')} |")

    def first(prefix):
        return next((e[0] for e in events if e[2].startswith(prefix) and e[0] >= inject), None)

    detect = min([x for x in (first("alert:firing"), first("watchdog:roles_changed")) if x] or [None]) if events else None
    rows = [
        ("탐지까지 (주입 → 첫 경보/감시기 인지)", detect),
        ("DB 승격 완료까지", first("watchdog:failover_done") or first("human:promote_done") or first("promote_done")),
        ("쓰기 가능한 DB 복구까지", first("db_primary_restored")),
        ("격리(차단) 조치까지", first("contain_done")),
    ]
    md += ["", "## 핵심 수치", "", "| 지표 | 값 |", "|---|---|"]
    for label, v in rows:
        if v:
            md.append(f"| {label} | {v - inject:.1f} s |")
    if k6:
        md.append(f"| 사용자 영향 시간 (주입 → 마지막 실패 요청) | {k6.get('impact_from_inject_s')} s |")
        md.append(f"| 오류 구간 길이 (첫 실패 → 마지막 실패) | {k6.get('error_window_s')} s |")
        md.append(f"| 실패 요청 / 전체 | {k6.get('failed')} / {k6.get('requests')} |")
        md.append(f"| 시험 중 가용성 | {k6.get('availability_during_test')} |")
        for label, key in (("주입 전", "phase_before"), ("장애 중", "phase_during"), ("복구 후", "phase_after")):
            p = k6.get(key) or {}
            if p.get("p95_ms") is not None:
                md.append(f"| {label} p95 | {p['p95_ms']} ms |")
    if sink:
        md.append(f"| 외부(모의)로 나간 유출 전송 횟수 | {len(sink)} 회 |")
    (rd / "summary.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print("\n".join(md))


if __name__ == "__main__":
    main(sys.argv[1])
