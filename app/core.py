"""YoE 공통 모듈: 설정, DB 풀, 캐시, 암호화, 인증, 접근 기록, 지표."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import logging
import os
import secrets
import socket
import sys
import time

import redis
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from prometheus_client import Counter, Gauge, Histogram
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool


def env_bool(name: str, default: bool) -> bool:
    return os.environ.get(name, str(default)).strip().lower() in {"1", "true", "yes", "on"}


NODE = os.environ.get("NODE_NAME", socket.gethostname())
DATA_IPS = [ip for ip in os.environ.get("DATA_IPS", "127.0.0.1").split(",") if ip]
CACHE_HOST = os.environ.get("CACHE_HOST", os.environ.get("DATA1_IP", DATA_IPS[0]))
CACHE_ENABLED = env_bool("APP_CACHE_ENABLED", True)
READ_FROM_STANDBY = env_bool("APP_READ_FROM_STANDBY", True)
PG_URL = os.environ.get("PG_URL", "http://127.0.0.1:9400")
PG_API_KEY = os.environ.get("PG_API_KEY", "")
PAY_COMMIT_TIMEOUT = float(os.environ.get("PAY_COMMIT_TIMEOUT", "5"))

logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(message)s")
log = logging.getLogger("yoe")


def jlog(**kw) -> None:
    log.info(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "node": NODE, **kw},
                        ensure_ascii=False, default=str))


# ---------------------------------------------------------------------------
# 지표
# ---------------------------------------------------------------------------
LATENCY_BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.2, 0.3, 0.5, 1.0, 2.0, 5.0, 10.0)
HTTP_REQUESTS = Counter("yoe_http_requests_total", "HTTP 요청 수", ["method", "route", "status"])
HTTP_LATENCY = Histogram("yoe_http_request_duration_seconds", "HTTP 응답 시간", ["method", "route"],
                         buckets=LATENCY_BUCKETS)
INFLIGHT = Gauge("yoe_inflight_requests", "처리 중인 요청 수")
CACHE_OPS = Counter("yoe_cache_requests_total", "캐시 조회 결과", ["result"])
DB_ERRORS = Counter("yoe_db_errors_total", "DB 오류", ["target"])
PAYMENTS = Counter("yoe_payments_total", "결제 처리 결과", ["result"])
RECONCILE = Counter("yoe_reconcile_total", "대사 작업 처리 결과", ["result"])
AUDIT_FAIL = Counter("yoe_audit_write_failures_total", "접근 기록 쓰기 실패")
LOGIN = Counter("yoe_login_total", "로그인 결과", ["result"])
APP_INFO = Gauge("yoe_app_info", "앱 설정", ["node", "cache_enabled", "read_from_standby"])
APP_INFO.labels(NODE, str(CACHE_ENABLED).lower(), str(READ_FROM_STANDBY).lower()).set(1)

# ---------------------------------------------------------------------------
# DB: 3대 다중 호스트. 쓰기는 read-write 인 노드(primary)를 libpq 가 찾는다. 전 구간 TLS.
# 죽은 호스트(전원 꺼짐)에 붙은 연결은 RST 없이 멈추므로 TCP 타임아웃을 짧게 둔다.
# ---------------------------------------------------------------------------
_HOSTS = ",".join(DATA_IPS)
_PORTS = ",".join("5432" for _ in DATA_IPS)
_BASE_DSN = (
    f"host={_HOSTS} port={_PORTS} dbname=yoe user=yoe password={os.environ.get('DB_APP_PASSWORD', '')} "
    f"sslmode={os.environ.get('DB_SSLMODE', 'require')} connect_timeout=2 "
    f"keepalives=1 keepalives_idle=5 keepalives_interval=2 keepalives_count=2 tcp_user_timeout=3000 "
    f"application_name=yoe-{NODE}"
)
PRIMARY_DSN = _BASE_DSN + " target_session_attrs=read-write"
READ_DSN = _BASE_DSN + (" target_session_attrs=prefer-standby" if READ_FROM_STANDBY else " target_session_attrs=read-write")

primary_pool = ConnectionPool(PRIMARY_DSN, min_size=2, max_size=12, timeout=3, max_lifetime=600,
                              check=ConnectionPool.check_connection, open=False, kwargs={"row_factory": dict_row})
read_pool = ConnectionPool(READ_DSN, min_size=2, max_size=8, timeout=3, max_lifetime=600,
                           check=ConnectionPool.check_connection, open=False, kwargs={"row_factory": dict_row})


# ---------------------------------------------------------------------------
# 캐시 (Valkey) + 회로 차단기. 캐시는 성능 부품: 죽어도 DB 로 우회한다.
# ---------------------------------------------------------------------------
class Cache:
    def __init__(self) -> None:
        self.client = redis.Redis(host=CACHE_HOST, port=6379, password=os.environ.get("CACHE_PASSWORD") or None,
                                  socket_timeout=0.2, socket_connect_timeout=0.2, decode_responses=True)
        self.open_until = 0.0

    def available(self) -> bool:
        return time.monotonic() >= self.open_until

    def trip(self, exc: Exception) -> None:
        self.open_until = time.monotonic() + 5
        CACHE_OPS.labels("error").inc()
        jlog(event="cache_error", error=type(exc).__name__)

    def get_json(self, key: str):
        if not (CACHE_ENABLED and self.available()):
            CACHE_OPS.labels("bypass").inc()
            return None
        try:
            raw = self.client.get(key)
        except redis.RedisError as exc:
            self.trip(exc)
            return None
        CACHE_OPS.labels("hit" if raw is not None else "miss").inc()
        return json.loads(raw) if raw is not None else None

    def set_json(self, key: str, value, ttl: float) -> None:
        if not (CACHE_ENABLED and self.available()):
            return
        try:
            self.client.set(key, json.dumps(value, default=str, ensure_ascii=False), px=int(ttl * 1000))
        except redis.RedisError as exc:
            self.trip(exc)

    def delete(self, *keys: str) -> None:
        if not self.available():
            return
        try:
            self.client.delete(*keys)
        except redis.RedisError as exc:
            self.trip(exc)

    def hit_limit(self, key: str, limit: int, window_s: int) -> bool | None:
        """고정 창 카운터. True=초과, False=허용, None=캐시 장애(판단 불가)"""
        if not self.available():
            return None
        try:
            pipe = self.client.pipeline()
            pipe.incr(key)
            pipe.expire(key, window_s, nx=True)
            n, _ = pipe.execute()
            return int(n) > limit
        except redis.RedisError as exc:
            self.trip(exc)
            return None

    def reset(self, key: str) -> None:
        self.delete(key)


cache = Cache()


# ---------------------------------------------------------------------------
# 개인정보 필드 암호화 (AES-256-GCM). 저장 형식: nonce(12) || ciphertext+tag
# ---------------------------------------------------------------------------
def _load_key() -> bytes:
    raw = os.environ.get("PII_ENCRYPTION_KEY", "")
    key = base64.urlsafe_b64decode(raw + "=" * (-len(raw) % 4)) if raw else b""
    if len(key) != 32:
        raise RuntimeError("PII_ENCRYPTION_KEY must decode to 32 bytes")
    return key


_AEAD = AESGCM(_load_key()) if os.environ.get("PII_ENCRYPTION_KEY") else None


def encrypt(text: str, aad: str) -> bytes:
    nonce = secrets.token_bytes(12)
    return nonce + _AEAD.encrypt(nonce, text.encode("utf-8"), aad.encode())


def decrypt(blob: bytes | memoryview, aad: str) -> str:
    blob = bytes(blob)
    return _AEAD.decrypt(blob[:12], blob[12:], aad.encode()).decode("utf-8")


# ---------------------------------------------------------------------------
# 비밀번호 (scrypt) 와 로그인 토큰 (HMAC-SHA256)
# ---------------------------------------------------------------------------
def hash_password(pw: str) -> str:
    salt = secrets.token_bytes(16)
    dk = hashlib.scrypt(pw.encode(), salt=salt, n=2**14, r=8, p=1, dklen=32)
    return "scrypt$" + base64.b64encode(salt).decode() + "$" + base64.b64encode(dk).decode()


def verify_password(pw: str, stored: str) -> bool:
    try:
        _, salt_b64, dk_b64 = stored.split("$")
        dk = hashlib.scrypt(pw.encode(), salt=base64.b64decode(salt_b64), n=2**14, r=8, p=1, dklen=32)
        return hmac.compare_digest(dk, base64.b64decode(dk_b64))
    except Exception:  # noqa: BLE001
        return False


_SESSION_KEY = os.environ.get("SESSION_SECRET", "").encode()
TOKEN_TTL = 12 * 3600


def issue_token(user_id: int) -> str:
    body = f"{user_id}.{int(time.time()) + TOKEN_TTL}"
    sig = hmac.new(_SESSION_KEY, body.encode(), hashlib.sha256).digest()
    return body + "." + base64.urlsafe_b64encode(sig).decode().rstrip("=")


def check_token(token: str) -> int | None:
    try:
        uid, exp, sig = token.split(".")
        body = f"{uid}.{exp}"
        want = base64.urlsafe_b64encode(hmac.new(_SESSION_KEY, body.encode(), hashlib.sha256).digest()).decode().rstrip("=")
        if not hmac.compare_digest(want, sig) or int(exp) < time.time():
            return None
        return int(uid)
    except Exception:  # noqa: BLE001
        return None


# ---------------------------------------------------------------------------
# 접근 기록 (개인정보 처리·로그인·결제). 추가만 가능한 테이블에 기록한다.
# 쓰기에 실패해도 요청은 막지 않되, 실패 수를 지표로 남겨 경보한다.
# ---------------------------------------------------------------------------
def audit(actor: str, action: str, *, user: int | None = None, order: int | None = None,
          ip: str | None = None, detail: str | None = None, conn=None) -> None:
    sql = ("insert into access_log (actor, action, target_user, target_order, ip, node, detail) "
           "values (%s, %s, %s, %s, %s, %s, %s)")
    args = (actor, action, user, order, ip, NODE, detail)
    try:
        if conn is not None:
            conn.execute(sql, args)
        else:
            with primary_pool.connection(timeout=2) as c:
                c.execute(sql, args)
    except Exception as exc:  # noqa: BLE001
        AUDIT_FAIL.inc()
        jlog(event="audit_write_failed", action=action, error=type(exc).__name__)
