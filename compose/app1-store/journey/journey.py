"""Synthetic journey (§10.2): login -> products -> cart -> order -> retrieve.
Runs continuously; each pass carries one trace_id + run_id. Logs a JSON business
result per journey — the 'business outcome' evidence class Correlix scores against.
"""
import json
import os
import sys
import time
import uuid
import urllib.request

BASE = os.environ.get("TARGET", "http://store-web:8080/api")
CLOUD = os.environ.get("CLOUD", "unknown")
INTERVAL = float(os.environ.get("INTERVAL_S", "30"))


def call(method: str, path: str, headers: dict) -> tuple[int, dict]:
    req = urllib.request.Request(BASE + path, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = resp.read().decode() or "{}"
        return resp.status, json.loads(body)


def out(rec: dict):
    print(json.dumps(rec), flush=True)


while True:
    trace_id = uuid.uuid4().hex
    run_id = os.environ.get("RUN_ID", "steady-state")
    h = {"X-Trace-Id": trace_id, "X-Run-Id": run_id, "Content-Type": "application/json"}
    started = time.time()
    step = "login"
    try:
        call("POST", "/login", h)
        step = "products"
        call("GET", "/products", h)
        step = "cart"
        call("POST", "/cart", h)
        step = "order"
        _, order = call("POST", "/order", h)
        step = "retrieve"
        code, got = call("GET", f"/order/{order['order_id']}", h)
        ok = code == 200 and got.get("status") == "placed"
        out({"ts": time.time(), "service": "journey", "app_id": "store", "cloud": CLOUD,
             "trace_id": trace_id, "run_id": run_id, "journey_ok": ok,
             "dur_ms": round((time.time() - started) * 1000, 1)})
    except Exception as exc:  # noqa: BLE001 - journey failure IS the signal
        out({"ts": time.time(), "service": "journey", "app_id": "store", "cloud": CLOUD,
             "trace_id": trace_id, "run_id": run_id, "journey_ok": False,
             "failed_step": step, "error": str(exc)[:200],
             "dur_ms": round((time.time() - started) * 1000, 1)})
    time.sleep(INTERVAL)
