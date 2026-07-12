"""store-api — App 1 Transactional Store orders API (HLD/LLD v1.0 §10.2).

Endpoints: /health/live, /health/ready, /login, /products, /cart, /order,
/order/{id}, /metrics. Structured JSON logs with trace_id/run_id; RED metrics.
Every request accepts (or mints) X-Trace-Id and X-Run-Id headers so Correlix can
correlate journeys end to end.
"""
import json
import logging
import os
import sys
import time
import uuid

import psycopg
import redis as redis_lib
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST

DB_DSN = os.environ.get("DB_DSN", "postgresql://store:store@127.0.0.1:5432/store")
CACHE_URL = os.environ.get("CACHE_URL", "redis://127.0.0.1:6379/0")
CLOUD = os.environ.get("CLOUD", "unknown")
APP_ID = "store"

REQS = Counter("store_api_requests_total", "requests", ["path", "method", "code"])
LAT = Histogram("store_api_request_seconds", "latency", ["path"])

log = logging.getLogger("store-api")
handler = logging.StreamHandler(sys.stdout)
handler.setFormatter(logging.Formatter("%(message)s"))
log.addHandler(handler)
log.setLevel(logging.INFO)


def jlog(level: str, msg: str, **fields):
    rec = {"ts": time.time(), "level": level, "service": "store-api",
           "app_id": APP_ID, "cloud": CLOUD, "msg": msg}
    rec.update(fields)
    log.info(json.dumps(rec))


app = FastAPI()


def db():
    return psycopg.connect(DB_DSN, connect_timeout=3)


def cache():
    return redis_lib.Redis.from_url(CACHE_URL, socket_timeout=2, socket_connect_timeout=2)


@app.on_event("startup")
def init_schema():
    for attempt in range(30):
        try:
            with db() as conn:
                conn.execute(
                    """CREATE TABLE IF NOT EXISTS orders (
                         id UUID PRIMARY KEY,
                         product TEXT NOT NULL,
                         qty INT NOT NULL,
                         status TEXT NOT NULL DEFAULT 'placed',
                         created_at TIMESTAMPTZ DEFAULT now())""")
                conn.commit()
            jlog("info", "schema ready")
            return
        except Exception as exc:  # noqa: BLE001 - startup retry loop
            jlog("warn", "db not ready", error=str(exc), attempt=attempt)
            time.sleep(2)
    jlog("error", "db unavailable after retries")


@app.middleware("http")
async def observe(request: Request, call_next):
    trace_id = request.headers.get("X-Trace-Id", uuid.uuid4().hex)
    run_id = request.headers.get("X-Run-Id", "")
    start = time.time()
    try:
        response = await call_next(request)
        code = response.status_code
    except Exception as exc:  # noqa: BLE001 - observed and re-raised as 500
        code = 500
        jlog("error", "unhandled", path=request.url.path, trace_id=trace_id,
             run_id=run_id, error=str(exc))
        response = Response(status_code=500, content="internal error")
    dur = time.time() - start
    path = request.url.path.split("/order/")[0] + ("/order/{id}" if "/order/" in request.url.path else "")
    REQS.labels(path, request.method, str(code)).inc()
    LAT.labels(path).observe(dur)
    jlog("info", "request", path=request.url.path, method=request.method,
         code=code, dur_ms=round(dur * 1000, 1), trace_id=trace_id, run_id=run_id)
    response.headers["X-Trace-Id"] = trace_id
    return response


@app.get("/health/live")
def live():
    return {"status": "ok"}


@app.get("/health/ready")
def ready():
    try:
        with db() as conn:
            conn.execute("SELECT 1")
        cache().ping()
    except Exception as exc:  # noqa: BLE001 - readiness converts to 503
        raise HTTPException(status_code=503, detail=str(exc))
    return {"status": "ready"}


@app.post("/login")
def login():
    token = uuid.uuid4().hex
    cache().setex(f"session:{token}", 900, "user")
    return {"token": token}


@app.get("/products")
def products():
    c = cache()
    hit = c.get("products")
    if hit:
        return json.loads(hit)
    items = [{"sku": f"SKU-{i}", "name": f"Widget {i}", "price": 9.99 + i} for i in range(10)]
    c.setex("products", 60, json.dumps(items))
    return items


@app.post("/cart")
def cart():
    return {"cart_id": uuid.uuid4().hex, "status": "open"}


@app.post("/order")
def place_order():
    oid = str(uuid.uuid4())
    with db() as conn:
        conn.execute("INSERT INTO orders (id, product, qty) VALUES (%s, %s, %s)",
                     (oid, "SKU-1", 1))
        conn.commit()
    return {"order_id": oid, "status": "placed"}


@app.get("/order/{oid}")
def get_order(oid: str):
    with db() as conn:
        row = conn.execute(
            "SELECT id, product, qty, status FROM orders WHERE id = %s", (oid,)).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="order not found")
    return {"order_id": str(row[0]), "product": row[1], "qty": row[2], "status": row[3]}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
