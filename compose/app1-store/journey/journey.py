"""Synthetic journeys (§10.2/§10.3/§10.4) — JOURNEY env selects: store | report | booking.
Each pass carries one trace_id + run_id and emits a JSON business-outcome record —
the ground-truth evidence class Correlix scores against.
"""
import json
import os
import time
import uuid
import urllib.request

JOURNEY = os.environ.get("JOURNEY", "store")
CLOUD = os.environ.get("CLOUD", "unknown")
INTERVAL = float(os.environ.get("INTERVAL_S", "30"))
RUN_ID = os.environ.get("RUN_ID", "steady-state")


def call(method: str, url: str, headers: dict, body: bytes = None) -> tuple[int, dict]:
    req = urllib.request.Request(url, method=method, headers=headers, data=body)
    with urllib.request.urlopen(req, timeout=10) as resp:
        raw = resp.read().decode() or "{}"
        return resp.status, json.loads(raw)


def out(rec: dict):
    print(json.dumps(rec), flush=True)


def journey_store(h: dict) -> tuple[bool, str]:
    base = os.environ.get("TARGET", "http://store-web:8080/api")
    step = "login"
    call("POST", base + "/login", h)
    step = "products"
    call("GET", base + "/products", h)
    step = "cart"
    call("POST", base + "/cart", h)
    step = "order"
    _, order = call("POST", base + "/order", h)
    step = "retrieve"
    code, got = call("GET", f"{base}/order/{order['order_id']}", h)
    return code == 200 and got.get("status") == "placed", step


def journey_report(h: dict) -> tuple[bool, str]:
    base = os.environ.get("TARGET", "http://report-api:8082")
    step = "submit"
    _, sub = call("POST", base + "/report", {**h, "Content-Type": "application/json"},
                  json.dumps({"payload": "nightly-metrics"}).encode())
    rid = sub["report_id"]
    step = "process"
    deadline = time.time() + 25
    while time.time() < deadline:
        _, st = call("GET", f"{base}/report/{rid}", h)
        if st.get("status") == "done":
            return True, step
        time.sleep(2)
    return False, "process-timeout"


def journey_booking(h: dict) -> tuple[bool, str]:
    base = os.environ.get("TARGET", "http://booking-gateway:8080")
    step = "book"
    code, res = call("GET", base + "/book", h)
    ok = code == 200 and res.get("status") == "confirmed" and res.get("paid") is True
    return ok, step


RUNNERS = {"store": journey_store, "report": journey_report, "booking": journey_booking}

while True:
    trace_id = uuid.uuid4().hex
    h = {"X-Trace-Id": trace_id, "X-Run-Id": RUN_ID}
    started = time.time()
    step = "start"
    try:
        ok, step = RUNNERS[JOURNEY](h)
        out({"ts": time.time(), "service": "journey", "app_id": JOURNEY, "cloud": CLOUD,
             "journey": JOURNEY, "trace_id": trace_id, "run_id": RUN_ID, "journey_ok": ok,
             "dur_ms": round((time.time() - started) * 1000, 1)})
    except Exception as exc:  # noqa: BLE001 - journey failure IS the signal
        out({"ts": time.time(), "service": "journey", "app_id": JOURNEY, "cloud": CLOUD,
             "journey": JOURNEY, "trace_id": trace_id, "run_id": RUN_ID, "journey_ok": False,
             "failed_step": step, "error": str(exc)[:200],
             "dur_ms": round((time.time() - started) * 1000, 1)})
    time.sleep(INTERVAL)
