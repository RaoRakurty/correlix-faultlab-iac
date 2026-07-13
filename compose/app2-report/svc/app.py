"""App 2 - Asynchronous Report Processor (HLD/LLD v1.0 §10.3).

One image, two roles via SERVICE env:
  api    — accept report requests: object to MinIO, job to RabbitMQ, status in PG
  worker — consume queue, read input object, produce output object, update status

JSON logs with trace_id/run_id for Correlix; poison payloads raise (retry-storm scenario).
"""
import io
import json
import logging
import os
import sys
import time
import uuid

import pika
import psycopg
from minio import Minio

SERVICE = os.environ.get("SERVICE", "api")
CLOUD = os.environ.get("CLOUD", "unknown")
DB_DSN = os.environ.get("DB_DSN", "postgresql://store:store@127.0.0.1:5432/store")
AMQP_URL = os.environ.get("AMQP_URL", "amqp://guest:guest@127.0.0.1:5672/%2f")
MINIO_ENDPOINT = os.environ.get("MINIO_ENDPOINT", "127.0.0.1:9000")
MINIO_KEY = os.environ.get("MINIO_KEY", "faultlab")
MINIO_SECRET = os.environ.get("MINIO_SECRET", "")
BUCKET = "reports"
QUEUE = "reports"

log = logging.getLogger("report")
handler = logging.StreamHandler(sys.stdout)
handler.setFormatter(logging.Formatter("%(message)s"))
log.addHandler(handler)
log.setLevel(logging.INFO)


def jlog(level: str, msg: str, **fields):
    rec = {"ts": time.time(), "level": level, "service": f"report-{SERVICE}",
           "app_id": "report", "cloud": CLOUD, "msg": msg}
    rec.update(fields)
    log.info(json.dumps(rec))


def db():
    return psycopg.connect(DB_DSN, connect_timeout=3)


def s3():
    return Minio(MINIO_ENDPOINT, access_key=MINIO_KEY, secret_key=MINIO_SECRET, secure=False)


def amqp_channel():
    conn = pika.BlockingConnection(pika.URLParameters(AMQP_URL))
    ch = conn.channel()
    ch.queue_declare(queue=QUEUE, durable=True)
    return conn, ch


def ensure_setup():
    for attempt in range(60):
        try:
            with db() as conn:
                conn.execute("""CREATE TABLE IF NOT EXISTS reports (
                    id UUID PRIMARY KEY, status TEXT NOT NULL,
                    submitted_at TIMESTAMPTZ DEFAULT now(),
                    completed_at TIMESTAMPTZ)""")
                conn.commit()
            c = s3()
            if not c.bucket_exists(BUCKET):
                c.make_bucket(BUCKET)
            amqp_channel()[0].close()
            jlog("info", "dependencies ready")
            return
        except Exception as exc:  # noqa: BLE001 - startup retry
            jlog("warn", "dependency not ready", error=str(exc)[:150], attempt=attempt)
            time.sleep(3)
    jlog("error", "dependencies unavailable after retries")


def run_api():
    import uvicorn
    from fastapi import FastAPI, HTTPException, Request
    from prometheus_client import Counter, generate_latest, CONTENT_TYPE_LATEST
    from fastapi import Response

    app = FastAPI()
    SUBMITTED = Counter("report_submitted_total", "reports submitted")

    @app.get("/health/live")
    def live():
        return {"status": "ok"}

    @app.get("/health/ready")
    def ready():
        try:
            with db() as conn:
                conn.execute("SELECT 1")
            s3().bucket_exists(BUCKET)
            amqp_channel()[0].close()
        except Exception as exc:  # noqa: BLE001
            raise HTTPException(status_code=503, detail=str(exc)[:200])
        return {"status": "ready"}

    @app.post("/report")
    async def submit(request: Request):
        body = await request.json()
        trace_id = request.headers.get("X-Trace-Id", uuid.uuid4().hex)
        rid = str(uuid.uuid4())
        payload = json.dumps({"report_id": rid, "input": body.get("payload", "")}).encode()
        s3().put_object(BUCKET, f"input/{rid}.json", io.BytesIO(payload), len(payload))
        with db() as conn:
            conn.execute("INSERT INTO reports (id, status) VALUES (%s, 'queued')", (rid,))
            conn.commit()
        conn2, ch = amqp_channel()
        ch.basic_publish(exchange="", routing_key=QUEUE,
                         body=json.dumps({"report_id": rid, "trace_id": trace_id}),
                         properties=pika.BasicProperties(delivery_mode=2))
        conn2.close()
        SUBMITTED.inc()
        jlog("info", "report submitted", report_id=rid, trace_id=trace_id)
        return {"report_id": rid, "status": "queued"}

    @app.get("/report/{rid}")
    def status(rid: str):
        with db() as conn:
            row = conn.execute("SELECT status FROM reports WHERE id = %s", (rid,)).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="unknown report")
        return {"report_id": rid, "status": row[0]}

    @app.get("/metrics")
    def metrics():
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    uvicorn.run(app, host="0.0.0.0", port=8082)


def run_worker():
    def handle(ch, method, properties, body):
        job = json.loads(body)
        rid = job["report_id"]
        trace_id = job.get("trace_id", "")
        started = time.time()
        try:
            obj = s3().get_object(BUCKET, f"input/{rid}.json")
            data = json.loads(obj.read())
            obj.close()
            if data.get("input") == "poison":
                raise ValueError("poison message")
            time.sleep(0.5)  # simulated processing
            out = json.dumps({"report_id": rid, "result": "processed",
                              "length": len(str(data))}).encode()
            s3().put_object(BUCKET, f"output/{rid}.json", io.BytesIO(out), len(out))
            with db() as conn:
                conn.execute("UPDATE reports SET status='done', completed_at=now() WHERE id=%s",
                             (rid,))
                conn.commit()
            ch.basic_ack(delivery_tag=method.delivery_tag)
            jlog("info", "report processed", report_id=rid, trace_id=trace_id,
                 dur_ms=round((time.time() - started) * 1000, 1))
        except Exception as exc:  # noqa: BLE001 - failure signal, requeue
            jlog("error", "report failed", report_id=rid, trace_id=trace_id,
                 error=str(exc)[:200])
            time.sleep(1)
            ch.basic_nack(delivery_tag=method.delivery_tag, requeue=True)

    while True:
        try:
            conn, ch = amqp_channel()
            ch.basic_qos(prefetch_count=1)
            ch.basic_consume(queue=QUEUE, on_message_callback=handle)
            jlog("info", "worker consuming")
            ch.start_consuming()
        except Exception as exc:  # noqa: BLE001 - reconnect loop
            jlog("warn", "amqp reconnect", error=str(exc)[:150])
            time.sleep(5)


if __name__ == "__main__":
    ensure_setup()
    if SERVICE == "worker":
        run_worker()
    else:
        run_api()
