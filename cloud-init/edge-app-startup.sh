#!/usr/bin/env bash
# Correlix edge-demo backend app — GCP startup-script equivalent of
# cloud-init/edge-app.yaml (debian-cloud image). Same three surfaces on :80:
#   /  200 (500 while boom armed) · /health always 200 · /boom arms · /heal clears
set -eu
install -d -m 0755 /opt/edge-app
cat >/opt/edge-app/app.py <<'PY'
#!/usr/bin/env python3
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
BOOM = "/run/edge-boom"
class H(BaseHTTPRequestHandler):
    server_version = "correlix-edge/1.0"
    def do_GET(self):
        p = self.path.split("?", 1)[0]
        if p == "/health":
            return self._r(200, "ok\n")
        if p == "/boom":
            open(BOOM, "w").close()
            return self._r(500, "boom armed\n")
        if p == "/heal":
            try:
                os.remove(BOOM)
            except FileNotFoundError:
                pass
            return self._r(200, "healed\n")
        if os.path.exists(BOOM):
            return self._r(500, "boom\n")
        return self._r(200, "correlix edge-demo app: OK\n")
    def _r(self, code, body):
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body.encode())
    def log_message(self, *a):
        return
HTTPServer(("0.0.0.0", 80), H).serve_forever()
PY
cat >/etc/systemd/system/edge-app.service <<'UNIT'
[Unit]
Description=Correlix edge-demo HTTP app
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/python3 /opt/edge-app/app.py
Restart=always
RestartSec=2
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now edge-app.service
