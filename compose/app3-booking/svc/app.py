"""App 3 - Booking Microservices (HLD/LLD v1.0 §10.4).

One image, five roles via ROLE env:
  gateway   -> booking-service          (ingress/routing/auth scenarios)
  booking   -> inventory+pricing+payment (fan-out, timeout, circuit scenarios)
  inventory -> PostgreSQL                (locks/pool scenarios)
  pricing   -> local compute             (latency scenarios via SLOW_MS)
  payment   -> terminal simulator        (loss/reset via Toxiproxy in front; FAIL_RATE)

Every hop propagates X-Trace-Id/X-Run-Id. 2s timeouts, one retry at booking.
"""
import json
import logging
import os
import random
import sys
import time
import uuid

import httpx
import psycopg
import uvicorn
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST

ROLE = os.environ.get("ROLE", "gateway")
CLOUD = os.environ.get("CLOUD", "unknown")
DB_DSN = os.environ.get("DB_DSN", "")
BOOKING_URL = os.environ.get("BOOKING_URL", "http://booking-service:8080")
INVENTORY_URL = os.environ.get("INVENTORY_URL", "http://inventory-service:8080")
PRICING_URL = os.environ.get("PRICING_URL", "http://pricing-service:8080")
PAYMENT_URL = os.environ.get("PAYMENT_URL", "http://toxiproxy:8095")
SLOW_MS = int(os.environ.get("SLOW_MS", "0"))
FAIL_RATE = float(os.environ.get("FAIL_RATE", "0"))

REQS = Counter("booking_requests_total", "requests", ["role", "path", "code"])
LAT = Histogram("booking_request_seconds", "latency", ["role", "path"])

log = logging.getLogger("booking")
h = logging.StreamHandler(sys.stdout)
h.setFormatter(logging.Formatter("%(message)s"))
log.addHandler(h)
log.setLevel(logging.INFO)


def jlog(level: str, msg: str, **fields):
    rec = {"ts": time.time(), "level": level, "service": f"{ROLE}-service" if ROLE != "gateway" else "booking-gateway",
           "app_id": "booking", "cloud": CLOUD, "msg": msg}
    rec.update(fields)
    log.info(json.dumps(rec))


app = FastAPI()


def hdrs(request: Request) -> dict:
    return {"X-Trace-Id": request.headers.get("X-Trace-Id", uuid.uuid4().hex),
            "X-Run-Id": request.headers.get("X-Run-Id", "")}


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.time()
    response = await call_next(request)
    dur = time.time() - start
    REQS.labels(ROLE, request.url.path, str(response.status_code)).inc()
    LAT.labels(ROLE, request.url.path).observe(dur)
    jlog("info", "request", path=request.url.path, code=response.status_code,
         dur_ms=round(dur * 1000, 1),
         trace_id=request.headers.get("X-Trace-Id", ""),
         run_id=request.headers.get("X-Run-Id", ""))
    return response


@app.get("/healthz")
def healthz():
    return {"status": "ok", "role": ROLE}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


if ROLE == "gateway":
    @app.get("/book")
    def book(request: Request):
        with httpx.Client(timeout=5.0) as c:
            r = c.get(f"{BOOKING_URL}/book", headers=hdrs(request))
        if r.status_code != 200:
            raise HTTPException(status_code=502, detail=f"booking-service: {r.status_code}")
        return r.json()

elif ROLE == "booking":
    @app.get("/book")
    def book(request: Request):
        headers = hdrs(request)
        result = {"booking_id": uuid.uuid4().hex}
        with httpx.Client(timeout=2.0) as c:
            for name, url, key in (("inventory", f"{INVENTORY_URL}/reserve", "reserved"),
                                   ("pricing", f"{PRICING_URL}/price", "price"),
                                   ("payment", f"{PAYMENT_URL}/pay", "paid")):
                last_exc = None
                for _attempt in range(2):  # one retry per dependency
                    try:
                        r = c.get(url, headers=headers)
                        if r.status_code == 200:
                            result[key] = r.json().get(key)
                            last_exc = None
                            break
                        last_exc = f"{name} http {r.status_code}"
                    except Exception as exc:  # noqa: BLE001 - dependency failure signal
                        last_exc = f"{name}: {str(exc)[:120]}"
                if last_exc:
                    jlog("error", "dependency failed", dependency=name, error=last_exc,
                         trace_id=headers["X-Trace-Id"])
                    raise HTTPException(status_code=502, detail=last_exc)
        result["status"] = "confirmed"
        return result

elif ROLE == "inventory":
    @app.on_event("startup")
    def init():
        for _ in range(30):
            try:
                with psycopg.connect(DB_DSN, connect_timeout=3) as conn:
                    conn.execute("""CREATE TABLE IF NOT EXISTS inventory (
                        item TEXT PRIMARY KEY, stock INT NOT NULL)""")
                    conn.execute("""INSERT INTO inventory VALUES ('room', 1000000)
                                    ON CONFLICT (item) DO NOTHING""")
                    conn.commit()
                return
            except Exception:  # noqa: BLE001 - startup retry
                time.sleep(2)

    @app.get("/reserve")
    def reserve():
        with psycopg.connect(DB_DSN, connect_timeout=2) as conn:
            row = conn.execute(
                "UPDATE inventory SET stock = stock - 1 WHERE item='room' AND stock > 0 "
                "RETURNING stock").fetchone()
            conn.commit()
        if not row:
            raise HTTPException(status_code=409, detail="out of stock")
        return {"reserved": True, "remaining": row[0]}

elif ROLE == "pricing":
    @app.get("/price")
    def price():
        if SLOW_MS:
            time.sleep(SLOW_MS / 1000)
        return {"price": round(80 + random.random() * 40, 2)}

elif ROLE == "payment":
    @app.get("/pay")
    def pay():
        if FAIL_RATE and random.random() < FAIL_RATE:
            raise HTTPException(status_code=500, detail="payment provider error")
        return {"paid": True, "ref": uuid.uuid4().hex}


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8080)
