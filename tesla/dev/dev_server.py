#!/usr/bin/env python3
"""Run the manager UI on a PC without a car.

Emulates the two pieces of PlaidBox the app relies on:
  * the static WebApp host (serves app/openlist.server/http on :49508)
  * the Host Bridge `exec` endpoint (runs backend/helper.sh like PlaidBox does)
and starts service/run against a scratch directory, so the whole app
(supervisor + OpenList + UI) can be exercised end to end:

    tesla/build.sh binary
    python3 tesla/dev/dev_server.py            # then open http://127.0.0.1:49508/

Nothing here ships to the car.
"""
import argparse
import json
import os
import signal
import subprocess
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

APP_ID = "openlist.server"
HERE = Path(__file__).resolve().parent
APP_DIR = HERE.parent / "app" / APP_ID

BRIDGE_JS = """
(function(){
  async function post(action, payload) {
    const r = await fetch('/api/v2/bridge/' + action, {method: 'POST',
      headers: {'Content-Type': 'application/json'}, body: JSON.stringify(payload || {})});
    return r.json();
  }
  window.TeslaAppStoreBridge = {
    appId: '%s', permissionLevel: 'L4', hasToken: true,
    getTheme: () => post('theme', {}),
    execHost: (cmd, helperArgs) => post('exec', helperArgs !== undefined ? {helper_args: helperArgs} : {cmd: cmd})
  };
})();
""" % APP_ID


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=49508)
    ap.add_argument("--root", default=str(HERE / ".devcar"), help="scratch directory standing in for the car")
    ap.add_argument("--theme", choices=["day", "night"], default="night")
    ap.add_argument("--no-service", action="store_true", help="do not start service/run")
    args = ap.parse_args()

    root = Path(args.root).resolve()
    svc_dir = root / "run" / "services" / APP_ID
    svc_dir.mkdir(parents=True, exist_ok=True)
    (root / "data").mkdir(exist_ok=True)
    env = dict(os.environ)
    env.update({
        "OPENLIST_TESLA_APP_DIR": str(APP_DIR),
        "OPENLIST_TESLA_DATA_DIR": str(root / "data"),
        "OPENLIST_TESLA_RUN_DIR": str(root / "run"),
        "OPENLIST_TESLA_SVC_DIR": str(svc_dir),
        "OPENLIST_TESLA_LOG": str(root / "svc.log"),
        "OPENLIST_TESLA_CTL": str(HERE / "fake_ctl.sh"),
    })

    def start_service() -> None:
        pid_file = svc_dir / "service.pid"
        try:
            os.kill(int(pid_file.read_text()), 0)
            return  # already running
        except (OSError, ValueError):
            pass
        with open(root / "svc.log", "ab") as log:
            p = subprocess.Popen(["/bin/bash", str(APP_DIR / "service" / "run")], env=env,
                                 stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        pid_file.write_text(f"{p.pid}\n")

    def stop_service() -> None:
        try:
            os.killpg(int((svc_dir / "service.pid").read_text()), signal.SIGTERM)
        except (OSError, ValueError):
            pass

    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(APP_DIR / "http"), **kw)

        def log_message(self, fmt, *a):  # keep the console quiet
            pass

        def _json(self, obj, code=200):
            body = json.dumps(obj, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path.split("?")[0] == "/appstore-bridge.js":
                body = BRIDGE_JS.encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/javascript")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            super().do_GET()

        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0)) or 0) or b"{}")
            action = self.path.rsplit("/", 1)[-1]
            if action == "theme":
                self._json({"ok": True, "ui_theme": {"mode": "auto", "effective_theme": args.theme}})
            elif action == "exec":
                helper_args = req.get("helper_args", "")
                # the service switch is owned by PlaidBox on the car; emulate it here
                word = helper_args.split(" ")[0]
                try:
                    out = subprocess.run(["/bin/bash", str(APP_DIR / "backend" / "helper.sh"), helper_args],
                                         env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                         stderr=subprocess.STDOUT, timeout=10)
                    rc, text = out.returncode, out.stdout.decode(errors="replace")
                except subprocess.TimeoutExpired:
                    rc, text = 124, ""
                if word == "start":
                    start_service()
                elif word == "stop":
                    stop_service()
                self._json({"ok": rc == 0, "uid": os.getuid(), "exit_code": rc, "stdout": text.rstrip("\n")})
            else:
                self._json({"ok": False, "message": "unsupported in dev server"}, 404)

    if not args.no_service:
        start_service()
    srv = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    print(f"manager UI:  http://127.0.0.1:{args.port}/   (scratch car root: {root})")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop_service()


if __name__ == "__main__":
    sys.exit(main())
