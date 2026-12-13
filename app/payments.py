"""결제 흐름과 대사(reconcile).

정확성 규칙 (SPEC 2장 · 사용자 결정)
1. 한 주문은 두 번 결제되지 않는다
   - PG 호출의 멱등키 = 주문 번호 → PG 는 같은 주문을 두 번 승인하지 않는다
   - DB 의 부분 유일 인덱스(주문당 approved 1건) → 원장에도 두 번 기록될 수 없다
   - 결제 시작 시 상태를 조건부로 바꿔(pending/failed → checking) 같은 주문의 동시 요청을 하나만 통과시킨다
2. '결제 완료' 응답은 확정 결제가 동기 standby 에 복제된 뒤에만 준다 (RPO 0)
   - 동기 복제는 결제 원장 트랜잭션에만 쓴다. 장바구니·주문 생성·접근 기록은 로컬 커밋(빠르고, standby 가
     모두 죽어도 멈추지 않는다. 장애 때 미결제 주문은 잃을 수 있지만 고객이 다시 주문하면 된다)
   - 동기 standby 가 없으면 PG 를 부르지 않고 503 (fail-closed: 실패는 괜찮고 잘못 기록되는 건 안 된다)
   - 커밋이 PAY_COMMIT_TIMEOUT 안에 복제 확인을 못 받으면 '결제 확인 중'(202) 으로 답하고 대사 작업이 확정한다
3. PG 응답을 못 받으면(타임아웃) 주문은 checking 에 남고, 대사 작업이 PG 에 조회해 승인/거절을 기록한다
"""
from __future__ import annotations

import json
import threading
import time
import urllib.error
import urllib.request

import psycopg

from core import (NODE, PAY_COMMIT_TIMEOUT, PAYMENTS, PG_API_KEY, PG_URL, RECONCILE, audit, jlog,
                  primary_pool)

# 동기 복제 대기가 취소되면 서버는 오류가 아니라 WARNING 을 보내고 COMMIT 은 '성공'한다.
#   message_primary: "canceling wait for synchronous replication due to user request"
#   detail         : "The transaction has already committed locally, but might not have been replicated to the standby."
REPLICATION_WARNINGS = ("synchronous replication", "might not have been replicated")


class PaymentUnavailable(Exception):
    """동기 standby 가 없어 결제를 받지 않는다 (재시도 가능)."""


# ---------------------------------------------------------------------------
# 모의 PG 클라이언트
# ---------------------------------------------------------------------------
def pg_request(method: str, path: str, body: dict | None = None, timeout: float = 5.0, idem: str | None = None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(PG_URL + path, data=data, method=method)
    req.add_header("Authorization", f"Bearer {PG_API_KEY}")
    req.add_header("Content-Type", "application/json")
    if idem:
        req.add_header("Idempotency-Key", idem)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def pg_key(order_id: int) -> str:
    return f"yoe-order-{order_id}"


# ---------------------------------------------------------------------------
# fail-closed 사전 점검
# ---------------------------------------------------------------------------
_sync_cache = {"at": 0.0, "n": 0}


def sync_standbys() -> int:
    if time.monotonic() - _sync_cache["at"] < 1.0:
        return _sync_cache["n"]
    with primary_pool.connection(timeout=3) as conn:
        n = conn.execute(
            "select count(*) as n from pg_stat_replication where sync_state in ('sync','quorum')").fetchone()["n"]
    _sync_cache.update(at=time.monotonic(), n=n)
    return n


# ---------------------------------------------------------------------------
# 원장 기록: 동기 복제 확인까지 기다리되, 시간 안에 확인 못 하면 '확인 중'
# ---------------------------------------------------------------------------
def _commit_bounded(conn) -> bool:
    """COMMIT 을 PAY_COMMIT_TIMEOUT 안에 끝낸다. 복제 확인을 못 받고 취소되면 False."""
    notices: list[str] = []
    conn.add_notice_handler(lambda d: notices.append(f"{d.message_primary or ''} {d.message_detail or ''}"))
    timer = threading.Timer(PAY_COMMIT_TIMEOUT, conn.cancel)
    timer.start()
    try:
        conn.commit()
    finally:
        timer.cancel()
    return not any(w in n for n in notices for w in REPLICATION_WARNINGS)


def record_result(order_id: int, amount: int, approved: bool, pg_tx_id: str | None, idem: str,
                  source: str, actor: str) -> str:
    """PG 결과를 원장과 주문에 기록한다. 반환: paid | failed | checking | already_paid"""
    conn = primary_pool.getconn(timeout=3)
    try:
        conn.autocommit = False
        try:
            # 확정 결제는 동기 standby 가 WAL 을 받은 뒤에만 커밋 완료 (앱 계정 기본값은 local)
            conn.execute("set local synchronous_commit = on")
            conn.execute(
                "insert into payments (order_id, status, amount, pg_tx_id, idempotency_key, source) "
                "values (%s, %s, %s, %s, %s, %s)",
                (order_id, "approved" if approved else "declined", amount, pg_tx_id, idem, source))
            conn.execute("update orders set status = %s, paid_at = case when %s then now() else paid_at end "
                         "where id = %s and status = 'checking'",
                         ("paid" if approved else "failed", approved, order_id))
            audit(actor, "payment_" + ("approved" if approved else "declined"), order=order_id,
                  detail=f"amount={amount} pg_tx={pg_tx_id} source={source}", conn=conn)
        except psycopg.errors.UniqueViolation:
            conn.rollback()
            return "already_paid"
        replicated = _commit_bounded(conn)
        if not replicated:
            PAYMENTS.labels("commit_unconfirmed").inc()
            return "checking"
        return "paid" if approved else "failed"
    finally:
        try:
            conn.rollback()
        except Exception:  # noqa: BLE001
            pass
        primary_pool.putconn(conn)


# ---------------------------------------------------------------------------
# 결제 API 본체
# ---------------------------------------------------------------------------
def pay(order_id: int, user_id: int, card_token: str, client_key: str, ip: str | None) -> tuple[int, dict]:
    with primary_pool.connection(timeout=3) as conn:
        order = conn.execute("select id, user_id, status, total from orders where id = %s", (order_id,)).fetchone()
        if order is None or order["user_id"] != user_id:
            return 404, {"detail": "order not found"}
        if order["status"] == "paid":
            pay_row = conn.execute("select id, pg_tx_id, amount, created_at from payments "
                                   "where order_id = %s and status = 'approved'", (order_id,)).fetchone()
            PAYMENTS.labels("replay").inc()
            return 200, {"status": "paid", "order_id": order_id, "replay": True, "payment": pay_row}
        if order["status"] == "cancelled":
            return 409, {"detail": "order cancelled"}
        if order["status"] == "checking":
            return 202, {"status": "checking", "order_id": order_id}

    # fail-closed: 동기 standby 가 없으면 결제 자체를 시작하지 않는다 (PG 호출 없음 = 과금 없음)
    if sync_standbys() < 1:
        PAYMENTS.labels("fail_closed").inc()
        raise PaymentUnavailable()

    # 결제 시작 기록 (조건부 전이: 같은 주문의 동시 결제 요청 중 하나만 통과)
    with primary_pool.connection(timeout=3) as conn:
        started = conn.execute("update orders set status = 'checking' where id = %s and user_id = %s "
                               "and status in ('pending','failed') returning total",
                               (order_id, user_id)).fetchone()
    if started is None:
        return 202, {"status": "checking", "order_id": order_id}
    amount = started["total"]

    try:
        code, res = pg_request("POST", "/v1/payments",
                               {"order_id": pg_key(order_id), "amount": amount, "card_token": card_token},
                               timeout=5.0, idem=pg_key(order_id))
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        # 응답을 못 받았다 = 승인됐을 수도 있다. checking 으로 두고 대사 작업이 PG 에 확인한다
        PAYMENTS.labels("pg_timeout").inc()
        jlog(event="pg_no_response", order_id=order_id, error=type(exc).__name__)
        return 202, {"status": "checking", "order_id": order_id}

    if code == 200 and res.get("status") == "approved":
        if res.get("amount") != amount:   # PG 승인 금액과 주문 금액이 다르면 기록하지 않는다
            PAYMENTS.labels("amount_mismatch").inc()
            jlog(event="amount_mismatch", order_id=order_id, pg_amount=res.get("amount"), amount=amount)
            return 202, {"status": "checking", "order_id": order_id}
        outcome = record_result(order_id, amount, True, res.get("pg_tx_id"), client_key, "api", f"user:{user_id}")
    elif code in (200, 402) and res.get("status") == "declined":
        outcome = record_result(order_id, amount, False, res.get("pg_tx_id"), client_key, "api", f"user:{user_id}")
    else:
        PAYMENTS.labels("pg_error").inc()
        return 202, {"status": "checking", "order_id": order_id}

    PAYMENTS.labels(outcome).inc()
    if outcome in ("paid", "already_paid"):
        return 200, {"status": "paid", "order_id": order_id, "amount": amount, "pg_tx_id": res.get("pg_tx_id"),
                     "node": NODE}
    if outcome == "failed":
        return 402, {"status": "failed", "order_id": order_id, "reason": res.get("reason", "declined")}
    return 202, {"status": "checking", "order_id": order_id}


# ---------------------------------------------------------------------------
# 대사 작업: checking 에 남은 주문을 PG 에 조회해 확정. 앱 여러 대 중 하나만 돈다(advisory lock)
# ---------------------------------------------------------------------------
LOCK_ID = 7_001


def reconcile_once(min_age_s: int = 10) -> dict:
    stats = {"paid": 0, "failed": 0, "reset": 0, "skipped": 0}
    with primary_pool.connection(timeout=3) as lockconn:
        got = lockconn.execute("select pg_try_advisory_lock(%s) as ok", (LOCK_ID,)).fetchone()["ok"]
        if not got:
            return stats
        try:
            with primary_pool.connection(timeout=3) as conn:
                rows = conn.execute(
                    "select id, total from orders where status = 'checking' "
                    "and updated_at < now() - make_interval(secs => %s) order by id limit 50", (min_age_s,)).fetchall()
            for o in rows:
                try:
                    code, res = pg_request("GET", f"/v1/payments/{pg_key(o['id'])}", timeout=3.0)
                except (urllib.error.URLError, TimeoutError, OSError):
                    stats["skipped"] += 1
                    continue
                if code == 200 and res.get("status") == "approved" and res.get("amount") == o["total"]:
                    r = record_result(o["id"], o["total"], True, res.get("pg_tx_id"), "reconcile",
                                      "reconcile", "system:reconcile")
                    stats["paid"] += r in ("paid", "already_paid")
                    if r == "already_paid":  # 원장에는 있는데 주문 상태만 못 바뀐 경우
                        with primary_pool.connection(timeout=3) as conn:
                            conn.execute("update orders set status='paid', paid_at=now() where id=%s "
                                         "and status='checking'", (o["id"],))
                elif code == 200 and res.get("status") == "declined":
                    record_result(o["id"], o["total"], False, res.get("pg_tx_id"), "reconcile",
                                  "reconcile", "system:reconcile")
                    stats["failed"] += 1
                elif code == 404:   # PG 가 요청을 받은 적 없다 → 다시 결제할 수 있게 되돌린다
                    with primary_pool.connection(timeout=3) as conn:
                        conn.execute("update orders set status='pending' where id=%s and status='checking'", (o["id"],))
                    audit("system:reconcile", "payment_reset", order=o["id"], detail="pg has no record")
                    stats["reset"] += 1
                else:
                    stats["skipped"] += 1
        finally:
            lockconn.execute("select pg_advisory_unlock(%s)", (LOCK_ID,))
    for k, v in stats.items():
        if v:
            RECONCILE.labels(k).inc(v)
    if any(stats.values()):
        jlog(event="reconcile", **stats)
    return stats


def reconcile_loop(stop: threading.Event, interval: float = 10.0) -> None:
    while not stop.wait(interval):
        try:
            reconcile_once()
        except Exception as exc:  # noqa: BLE001 - DB 장애 중에도 루프는 계속
            jlog(event="reconcile_error", error=type(exc).__name__)
