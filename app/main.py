"""YoE API - 소규모 의류 브랜드 자사몰 (과제용, 테스트 데이터만 사용)."""
from __future__ import annotations

import json
import os
import threading
import time
from pathlib import Path

import psycopg
from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
from fastapi.responses import HTMLResponse, JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest
from pydantic import BaseModel, Field

import payments
from core import (DB_ERRORS, HTTP_LATENCY, HTTP_REQUESTS, INFLIGHT, LOGIN, NODE, audit, cache, check_token,
                  decrypt, encrypt, hash_password, issue_token, jlog, primary_pool, read_pool, verify_password)

SEED_USERS = int(os.environ.get("SEED_USERS", "300"))
TEST_PASSWORD = os.environ.get("TEST_USER_PASSWORD", "yoe-test-1234")   # 공개된 테스트 계정 비밀번호 (실사용자 없음)

app = FastAPI(title="YoE API", version="2.0.0")
_stop = threading.Event()


# ---------------------------------------------------------------------------
# 기동: DB 연결(비동기), 테스트 회원 생성, 대사 작업 시작
# ---------------------------------------------------------------------------
def seed_users() -> None:
    """테스트 회원을 암호화해 넣는다. 여러 앱이 동시에 떠도 한 대만 한다(advisory lock)."""
    for _ in range(60):
        try:
            with primary_pool.connection(timeout=5) as conn:
                if not conn.execute("select pg_try_advisory_lock(7002) as ok").fetchone()["ok"]:
                    return
                try:
                    have = conn.execute("select count(*) as n from users").fetchone()["n"]
                    for i in range(have + 1, SEED_USERS + 1):
                        email = f"user{i:04d}@yoe.test"
                        aad = f"user:{email}"
                        conn.execute(
                            "insert into users (email, password_hash, name_enc, phone_enc, address_enc) "
                            "values (%s, %s, %s, %s, %s) on conflict (email) do nothing",
                            (email, hash_password(TEST_PASSWORD), encrypt(f"테스트고객{i}", aad),
                             encrypt(f"010-0000-{i:04d}", aad), encrypt(f"서울시 가상구 테스트로 {i}길", aad)))
                    if have < SEED_USERS:
                        jlog(event="seeded_users", count=SEED_USERS - have)
                finally:
                    conn.execute("select pg_advisory_unlock(7002)")
            return
        except Exception as exc:  # noqa: BLE001 - DB 가 아직 준비 안 됐을 수 있다
            jlog(event="seed_wait", error=type(exc).__name__)
            time.sleep(5)


@app.on_event("startup")
def _startup() -> None:
    primary_pool.open(wait=False)
    read_pool.open(wait=False)
    threading.Thread(target=seed_users, daemon=True).start()
    threading.Thread(target=payments.reconcile_loop, args=(_stop,), daemon=True).start()
    jlog(event="startup")


@app.on_event("shutdown")
def _shutdown() -> None:
    _stop.set()
    primary_pool.close()
    read_pool.close()


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    INFLIGHT.inc()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        response.headers["X-Served-By"] = NODE
        response.headers["Strict-Transport-Security"] = "max-age=31536000"
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Cache-Control"] = "no-store" if request.url.path.startswith("/api/") else "no-cache"
        return response
    finally:
        INFLIGHT.dec()
        elapsed = time.perf_counter() - start
        route = getattr(request.scope.get("route"), "path", "unmatched")
        if route != "/metrics":
            HTTP_REQUESTS.labels(request.method, route, str(status)).inc()
            HTTP_LATENCY.labels(request.method, route).observe(elapsed)
            jlog(method=request.method, path=route, status=status, ms=round(elapsed * 1000, 2),
                 client=request.client.host if request.client else None)


def client_ip(request: Request) -> str | None:
    return request.client.host if request.client else None


def current_user(authorization: str = Header(default="")) -> int:
    uid = check_token(authorization.removeprefix("Bearer ").strip())
    if uid is None:
        raise HTTPException(401, "login required")
    return uid


def db_unavailable(target: str, exc: Exception):
    DB_ERRORS.labels(target).inc()
    return HTTPException(503, f"temporarily unavailable, retry ({type(exc).__name__})")


# ---------------------------------------------------------------------------
# 기본
# ---------------------------------------------------------------------------
INDEX_HTML = (Path(__file__).parent / "static" / "index.html").read_text(encoding="utf-8")


@app.get("/", response_class=HTMLResponse)
def index() -> str:
    return INDEX_HTML


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok", "node": NODE}


@app.get("/readyz")
def readyz() -> JSONResponse:
    try:
        with primary_pool.connection(timeout=2) as conn:
            conn.execute("select 1")
        return JSONResponse({"status": "ready", "node": NODE})
    except Exception as exc:  # noqa: BLE001
        return JSONResponse({"status": "not_ready", "node": NODE, "error": type(exc).__name__}, 503)


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


# ---------------------------------------------------------------------------
# 로그인 (시도 제한: 이메일별 5회/5분, IP 별 30회/5분)
# ---------------------------------------------------------------------------
class LoginIn(BaseModel):
    email: str = Field(min_length=3, max_length=120)
    password: str = Field(min_length=1, max_length=128)


@app.post("/api/auth/login")
def login(body: LoginIn, request: Request) -> dict:
    ip = client_ip(request)
    email = body.email.strip().lower()
    for key, limit in ((f"rl:login:{email}", 5), (f"rl:login-ip:{ip}", 30)):
        if cache.get_json(key + ":blocked"):
            LOGIN.labels("rate_limited").inc()
            raise HTTPException(429, "too many attempts, wait 5 minutes")
    try:
        with primary_pool.connection() as conn:
            row = conn.execute("select id, password_hash from users where email = %s", (email,)).fetchone()
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    if row is None or not verify_password(body.password, row["password_hash"]):
        LOGIN.labels("fail").inc()
        for key, limit in ((f"rl:login:{email}", 5), (f"rl:login-ip:{ip}", 30)):
            if cache.hit_limit(key, limit, 300):
                cache.set_json(key + ":blocked", True, 300)
        audit("anonymous", "login_fail", user=row["id"] if row else None, ip=ip, detail=email[:3] + "***")
        raise HTTPException(401, "invalid email or password")
    cache.reset(f"rl:login:{email}")
    LOGIN.labels("ok").inc()
    audit(f"user:{row['id']}", "login_ok", user=row["id"], ip=ip)
    return {"token": issue_token(row["id"]), "user_id": row["id"]}


@app.get("/api/me")
def me(request: Request, uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn:
            u = conn.execute("select id, email, name_enc, phone_enc, address_enc from users where id=%s", (uid,)).fetchone()
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    aad = f"user:{u['email']}"
    audit(f"user:{uid}", "pii_view", user=uid, ip=client_ip(request), detail="own profile")
    return {"id": u["id"], "email": u["email"], "name": decrypt(u["name_enc"], aad),
            "phone": decrypt(u["phone_enc"], aad), "address": decrypt(u["address_enc"], aad)}


# ---------------------------------------------------------------------------
# 상품 (캐시 → standby → primary)
# ---------------------------------------------------------------------------
def read_query(sql: str, params: tuple = ()):
    last = None
    for pool, target in ((read_pool, "read"), (primary_pool, "primary")):
        try:
            with pool.connection() as conn:
                return conn.execute(sql, params).fetchall()
        except Exception as exc:  # noqa: BLE001
            DB_ERRORS.labels(target).inc()
            last = exc
    raise HTTPException(503, f"temporarily unavailable, retry ({type(last).__name__})")


@app.get("/api/products")
def list_products() -> list:
    cached = cache.get_json("products:list")
    if cached is not None:
        return cached
    rows = read_query("select p.id, p.name, p.category, p.price, coalesce(sum(v.stock),0)::int as stock "
                      "from products p left join variants v on v.product_id = p.id group by p.id order by p.id")
    data = json.loads(json.dumps(rows, default=str))
    cache.set_json("products:list", data, 5)
    return data


@app.get("/api/products/{pid}")
def get_product(pid: int) -> dict:
    cached = cache.get_json(f"product:{pid}")
    if cached is not None:
        return cached
    rows = read_query("select p.id, p.name, p.category, p.price, p.description, v.id as variant_id, v.size, "
                      "v.color, v.stock from products p join variants v on v.product_id = p.id "
                      "where p.id = %s order by v.id", (pid,))
    if not rows:
        raise HTTPException(404, "product not found")
    p = rows[0]
    data = {"id": p["id"], "name": p["name"], "category": p["category"], "price": p["price"],
            "description": p["description"],
            "variants": [{"id": r["variant_id"], "size": r["size"], "color": r["color"], "stock": r["stock"]} for r in rows]}
    cache.set_json(f"product:{pid}", data, 2)
    return data


# ---------------------------------------------------------------------------
# 장바구니
# ---------------------------------------------------------------------------
class CartIn(BaseModel):
    variant_id: int
    qty: int = Field(ge=0, le=10)


@app.get("/api/cart")
def get_cart(uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn:
            items = conn.execute(
                "select c.variant_id, c.qty, v.size, v.color, p.name, p.price, p.price * c.qty as subtotal "
                "from cart_items c join variants v on v.id = c.variant_id join products p on p.id = v.product_id "
                "where c.user_id = %s order by c.variant_id", (uid,)).fetchall()
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    return {"items": items, "total": sum(i["subtotal"] for i in items)}


@app.put("/api/cart")
def put_cart(body: CartIn, uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn:
            if body.qty == 0:
                conn.execute("delete from cart_items where user_id=%s and variant_id=%s", (uid, body.variant_id))
            else:
                conn.execute("insert into cart_items (user_id, variant_id, qty) values (%s, %s, %s) "
                             "on conflict (user_id, variant_id) do update set qty = excluded.qty",
                             (uid, body.variant_id, body.qty))
    except psycopg.errors.ForeignKeyViolation:
        raise HTTPException(404, "variant not found") from None
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    return get_cart(uid)


# ---------------------------------------------------------------------------
# 주문: 재고 차감과 주문 생성을 한 트랜잭션으로
# ---------------------------------------------------------------------------
class Recipient(BaseModel):
    name: str = Field(min_length=1, max_length=40)
    phone: str = Field(pattern=r"^[0-9-]{9,15}$")
    address: str = Field(min_length=3, max_length=200)


class Item(BaseModel):
    variant_id: int
    qty: int = Field(ge=1, le=10)


class OrderIn(BaseModel):
    recipient: Recipient | None = None          # 없으면 회원 정보의 배송지
    items: list[Item] | None = Field(default=None, max_length=10)  # 없으면 장바구니 전체 (바로 구매용)


@app.post("/api/orders", status_code=201)
def create_order(body: OrderIn, request: Request, uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn, conn.transaction():
            if body.items:
                items = [{"variant_id": i.variant_id, "qty": i.qty} for i in body.items]
            else:
                items = conn.execute("select variant_id, qty from cart_items where user_id=%s", (uid,)).fetchall()
            if not items:
                raise HTTPException(400, "cart is empty")
            lines = []
            for it in sorted(items, key=lambda x: x["variant_id"]):   # 같은 순서로 잠가 교착을 피한다
                row = conn.execute(
                    "update variants v set stock = stock - %s from products p "
                    "where v.id = %s and p.id = v.product_id and v.stock >= %s returning p.price",
                    (it["qty"], it["variant_id"], it["qty"])).fetchone()
                if row is None:
                    raise HTTPException(409, f"out of stock: variant {it['variant_id']}")
                lines.append((it["variant_id"], it["qty"], row["price"]))
            total = sum(q * p for _, q, p in lines)
            if body.recipient:
                rname, rphone, raddr = body.recipient.name, body.recipient.phone, body.recipient.address
            else:
                u = conn.execute("select email, name_enc, phone_enc, address_enc from users where id=%s", (uid,)).fetchone()
                aad_u = f"user:{u['email']}"
                rname, rphone, raddr = (decrypt(u["name_enc"], aad_u), decrypt(u["phone_enc"], aad_u),
                                        decrypt(u["address_enc"], aad_u))
            # 주문 번호를 먼저 받아, 암호문의 AAD 에 묶는다 (다른 주문으로 옮겨 붙인 암호문은 복호화되지 않는다)
            oid = conn.execute("select nextval('orders_id_seq') as id").fetchone()["id"]
            aad = f"order:{oid}"
            conn.execute(
                "insert into orders (id, user_id, total, recipient_name_enc, recipient_phone_enc, address_enc) "
                "values (%s, %s, %s, %s, %s, %s)",
                (oid, uid, total, encrypt(rname, aad), encrypt(rphone, aad), encrypt(raddr, aad)))
            for vid, q, price in lines:
                conn.execute("insert into order_items (order_id, variant_id, qty, unit_price) values (%s,%s,%s,%s)",
                             (oid, vid, q, price))
            if not body.items:
                conn.execute("delete from cart_items where user_id=%s", (uid,))
            audit(f"user:{uid}", "order_create", user=uid, order=oid, ip=client_ip(request),
                  detail=f"total={total}", conn=conn)
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    return {"order_id": oid, "total": total, "status": "pending"}


@app.get("/api/orders")
def my_orders(uid: int = Depends(current_user)) -> list:
    try:
        with primary_pool.connection() as conn:
            return conn.execute("select id, status, total, created_at, paid_at from orders where user_id=%s "
                                "order by id desc limit 20", (uid,)).fetchall()
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None


@app.get("/api/orders/{oid}")
def order_detail(oid: int, request: Request, uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn:
            o = conn.execute("select * from orders where id=%s and user_id=%s", (oid, uid)).fetchone()
            if o is None:
                raise HTTPException(404, "order not found")
            items = conn.execute("select oi.variant_id, oi.qty, oi.unit_price, p.name, v.size, v.color "
                                 "from order_items oi join variants v on v.id = oi.variant_id "
                                 "join products p on p.id = v.product_id where oi.order_id=%s", (oid,)).fetchall()
            pays = conn.execute("select id, status, amount, pg_tx_id, source, created_at from payments "
                                "where order_id=%s order by id", (oid,)).fetchall()
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    aad = f"order:{oid}"
    audit(f"user:{uid}", "pii_view", user=uid, order=oid, ip=client_ip(request), detail="order recipient")
    return {"id": o["id"], "status": o["status"], "total": o["total"], "created_at": o["created_at"],
            "paid_at": o["paid_at"], "items": items, "payments": pays,
            "recipient": {"name": decrypt(o["recipient_name_enc"], aad), "phone": decrypt(o["recipient_phone_enc"], aad),
                          "address": decrypt(o["address_enc"], aad)}}


class PayIn(BaseModel):
    card_token: str = Field(default="tok_test_ok", pattern=r"^tok_[a-z_]{2,30}$")


@app.post("/api/orders/{oid}/pay")
def pay_order(oid: int, body: PayIn, request: Request, uid: int = Depends(current_user),
              idempotency_key: str = Header(min_length=8, max_length=64)) -> JSONResponse:
    try:
        code, res = payments.pay(oid, uid, body.card_token, idempotency_key, client_ip(request))
    except payments.PaymentUnavailable:
        return JSONResponse({"status": "unavailable", "detail": "결제를 잠시 받을 수 없습니다. 잠시 후 다시 시도해 주세요.",
                             "retry": True}, 503, headers={"Retry-After": "10"})
    except Exception as exc:  # noqa: BLE001 - DB 장애 등: 결과가 확정되지 않았으므로 재시도 가능으로 응답
        DB_ERRORS.labels("primary").inc()
        jlog(event="pay_error", order_id=oid, error=type(exc).__name__)
        return JSONResponse({"status": "unavailable", "detail": "잠시 후 다시 시도해 주세요.", "retry": True}, 503,
                            headers={"Retry-After": "5"})
    return JSONResponse(json.loads(json.dumps(res, default=str)), code)


@app.post("/api/orders/{oid}/cancel")
def cancel_order(oid: int, request: Request, uid: int = Depends(current_user)) -> dict:
    try:
        with primary_pool.connection() as conn, conn.transaction():
            row = conn.execute("update orders set status='cancelled' where id=%s and user_id=%s "
                               "and status in ('pending','failed') returning id", (oid, uid)).fetchone()
            if row is None:
                raise HTTPException(409, "only unpaid orders can be cancelled")
            for it in conn.execute("select variant_id, qty from order_items where order_id=%s", (oid,)).fetchall():
                conn.execute("update variants set stock = stock + %s where id=%s", (it["qty"], it["variant_id"]))
            audit(f"user:{uid}", "order_cancel", user=uid, order=oid, ip=client_ip(request), conn=conn)
    except HTTPException:
        raise
    except Exception as exc:  # noqa: BLE001
        raise db_unavailable("primary", exc) from None
    return {"order_id": oid, "status": "cancelled"}
