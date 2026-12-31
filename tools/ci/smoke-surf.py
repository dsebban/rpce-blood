#!/usr/bin/env python3
"""The surf plugin CLI and the surf Oracle route, offline: fake cookies and a local mock server.

usage: tools/ci/smoke-surf.py [<rpce-blood-bin>]
"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "./rpce-blood")
SECRET = "smoke-fake-cookie-value"
REPLY = "SURF_SMOKE_OK"
SEEN = []


def fail(message):
    sys.exit(f"  [FAIL] surf: {message}")


class Mock(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        SEEN.append((self.path, body.get("model")))
        message = {"role": "assistant", "content": REPLY}
        if body.get("stream"):
            chunk = {"choices": [{"index": 0, "delta": message, "finish_reason": "stop"}]}
            out, kind = f"data: {json.dumps(chunk)}\n\ndata: [DONE]\n\n", "text/event-stream"
        else:
            out, kind = json.dumps({"choices": [{"index": 0, "message": message}]}), "application/json"
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out.encode())

    def log_message(self, *args):
        pass


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp).resolve()
        repo = root / "repo"
        repo.mkdir()
        (repo / "a.txt").write_text("a\n")
        env = {k: v for k, v in os.environ.items() if not k.startswith(("REPOPROMPT_", "SURF_"))}
        # HOME is replaced so a developer's real ~/.surf-blood cookies are never picked up.
        env.update(HOME=str(root), REPOPROMPT_STATE_DIR=str(root / "state"), SURF_GEMINI_TRANSPORT="http")

        def run(*args, extra=None):
            return subprocess.run(
                [BIN, *args], env={**env, **(extra or {})}, cwd=repo, capture_output=True, text=True, timeout=60
            )

        models = run("surf", "models")
        if models.returncode or "surf/gemini-4-carbon-high" not in models.stdout:
            fail(f"models: {models.stdout}{models.stderr}")

        missing = run("surf", "status")
        if not missing.returncode or "surf wizard" not in missing.stdout + missing.stderr:
            fail(f"status without cookies must fail and name the wizard: {missing.stdout}{missing.stderr}")

        bundle = root / "cookies.json"
        cookies = [
            {"name": name, "value": SECRET, "domain": ".google.com", "path": "/", "expires": 4102444800}
            for name in ("__Secure-1PSID", "__Secure-1PSIDTS")
        ]
        bundle.write_text(json.dumps({"version": 1, "cookies": cookies}))
        imported = run("surf", "import", "--file", str(bundle))
        status = run("surf", "status", "--raw-json")
        stored = list((root / "state").rglob("surf/cookies/default.json"))
        if imported.returncode or status.returncode or len(stored) != 1:
            fail(f"import/status: {imported.stdout}{imported.stderr}{status.stdout}{status.stderr}")
        if stored[0].stat().st_mode & 0o777 != 0o600:
            fail(f"cookie file mode is {oct(stored[0].stat().st_mode & 0o777)}, want 0600")
        if SECRET in imported.stdout + imported.stderr + status.stdout + status.stderr:
            fail("a cookie value was printed")

        server = ThreadingHTTPServer(("127.0.0.1", 0), Mock)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = {"SURF_BLOOD_BASE_URL": f"http://127.0.0.1:{server.server_port}/v1"}
        bound = run("-c", "bind_context", "-j", json.dumps({"op": "bind", "working_dirs": [str(repo)]}))
        args = {"new_chat": True, "mode": "chat", "model": "surf/gemini-4-hydrogen-high", "message": "hi"}
        asked = run("-c", "ask_oracle", "-j", json.dumps(args), "--raw-json", extra=base)
        server.shutdown()
        if bound.returncode or asked.returncode or REPLY not in asked.stdout:
            fail(f"ask_oracle through surf: {asked.stdout}{asked.stderr}")
        if not SEEN or not SEEN[0][0].endswith("/chat/completions") or "gemini-4-hydrogen-high" not in SEEN[0][1]:
            fail(f"unexpected request to the surf server: {SEEN}")


main()
