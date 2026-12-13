#!/usr/bin/env python3
"""결제 정확성 검증 (SPEC 4장 '정확성' 목표의 판정기).

입력
  --console  k6 console 로그 (PAID <order_id> 줄 = 고객이 '결제 완료' 응답을 받은 주문)
  --db       DB 에서 뽑은 JSON: {"orders":[{id,status,total}], "approved":[{order_id,amount,n}], "chain":{ok,checked}}
  --ledger   모의 PG 의 승인 원장 JSON: {"approved":[{order_id, amount, attempts, ...}]}
판정
  1) 확정 결제 손실 (RPO): '결제 완료'를 받은 주문이 DB 에서 paid 가 아니면 손실
  2) 중복 결제: PG 승인 원장에 같은 주문이 2건 이상, 또는 DB 에 같은 주문의 approved 가 2건 이상
  3) 금액 불일치: DB 결제 금액 ≠ 주문 금액, 또는 PG 승인 금액 ≠ DB 결제 금액
  4) 원장 무결성: 해시 체인 검증 결과
  5) 미확정: PG 는 승인했는데 DB 에 결제가 없는 주문 (대사 작업 대상, 시간이 지나면 0 이어야 함)
"""
import argparse
import json
import re
from collections import Counter
from pathlib import Path


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--console", nargs="*", default=[])
    ap.add_argument("--db", required=True)
    ap.add_argument("--ledger", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    confirmed = set()
    for c in a.console:
        p = Path(c)
        if p.exists():
            confirmed |= {int(m) for m in re.findall(r"PAID (\d+)", p.read_text(encoding="utf-8", errors="ignore"))}
    db = json.loads(Path(a.db).read_text(encoding="utf-8"))
    ledger = json.loads(Path(a.ledger).read_text(encoding="utf-8")).get("approved", [])

    orders = {o["id"]: o for o in (db.get("orders") or [])}
    approved_db = {}
    dup_db = []
    for p in db.get("approved") or []:
        approved_db[p["order_id"]] = p["amount"]
        if p.get("n", 1) > 1:
            dup_db.append(p["order_id"])

    pg_by_order = Counter()
    pg_amount = {}
    for r in ledger:
        m = re.match(r"yoe-order-(\d+)$", str(r.get("order_id") or r.get("idem_key") or ""))
        if not m:
            continue
        oid = int(m.group(1))
        pg_by_order[oid] += 1
        pg_amount[oid] = r.get("amount")

    lost = sorted(o for o in confirmed if orders.get(o, {}).get("status") != "paid")
    dup_pg = sorted(o for o, n in pg_by_order.items() if n > 1)
    mismatch_order = sorted(o for o, amt in approved_db.items() if o in orders and orders[o]["total"] != amt)
    mismatch_pg = sorted(o for o, amt in approved_db.items() if o in pg_amount and pg_amount[o] != amt)
    pg_not_in_db = sorted(o for o in pg_amount if o not in approved_db)
    paid_without_payment = sorted(o for o, r in orders.items() if r["status"] == "paid" and o not in approved_db)
    checking = sorted(o for o, r in orders.items() if r["status"] == "checking")
    chain = db.get("chain") or {}

    res = {
        "confirmed_by_client": len(confirmed),
        "lost_confirmed_payments": lost,
        "duplicate_charges_pg": dup_pg,
        "duplicate_approved_db": dup_db,
        "amount_mismatch_order_vs_payment": mismatch_order,
        "amount_mismatch_pg_vs_db": mismatch_pg,
        "pg_approved_not_in_db": pg_not_in_db,
        "paid_without_payment": paid_without_payment,
        "orders_still_checking": checking,
        "ledger_chain_ok": chain.get("ok"), "ledger_rows_checked": chain.get("checked"),
        "db_paid_orders": sum(1 for r in orders.values() if r["status"] == "paid"),
        "pg_approved_orders": len(pg_by_order),
    }
    ok = lambda xs: "0건 ✅" if not xs else f"{len(xs)}건 ❌ {xs[:10]}"
    md = [
        "| 검사 | 결과 |", "|---|---|",
        f"| 고객이 '결제 완료'를 받은 주문 | {len(confirmed)}건 |",
        f"| 그중 DB 에서 결제 완료가 아닌 주문 (확정 결제 손실, RPO) | {ok(lost)} |",
        f"| 중복 결제 (PG 승인 2건 이상) | {ok(dup_pg)} |",
        f"| 중복 기록 (DB approved 2건 이상) | {ok(dup_db)} |",
        f"| 금액 불일치 (주문 ≠ 결제) | {ok(mismatch_order)} |",
        f"| 금액 불일치 (PG ≠ DB) | {ok(mismatch_pg)} |",
        f"| 결제 기록 없는 결제완료 주문 | {ok(paid_without_payment)} |",
        f"| PG 승인됐지만 DB 미기록 (대사 대기) | {len(pg_not_in_db)}건 {pg_not_in_db[:10]} |",
        f"| 아직 '확인 중' 주문 | {len(checking)}건 |",
        f"| 결제 원장 해시 체인 | {'정상 ✅' if chain.get('ok') else '깨짐 ❌'} ({chain.get('checked')}행 검사) |",
        f"| DB 결제완료 주문 / PG 승인 주문 | {res['db_paid_orders']} / {res['pg_approved_orders']} |",
    ]
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "payment_verification.json").write_text(json.dumps(res, indent=2, ensure_ascii=False), encoding="utf-8")
    (out / "payment_verification.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print("\n".join(md))


if __name__ == "__main__":
    main()
