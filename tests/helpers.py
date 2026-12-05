"""Shared test helpers: a throwaway data folder and a running server."""

import http.client
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

DESKCTL = os.path.join(ROOT, "deskctl")


class DataDirTest(unittest.TestCase):
    """Each test gets an empty DESKWIDGETS_HOME; commands are dry-run and never notify the desktop."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="deskwidgets-test-")
        self._env = {k: os.environ.get(k) for k in ("DESKWIDGETS_HOME", "DESKWIDGETS_DRY_RUN",
                                                    "DESKWIDGETS_NO_OS_NOTIFY", "DESKWIDGETS_CAL_WAIT",
                                                    "DESKWIDGETS_ROLE", "HERDR_PANE_ID", "HERDR_TAB_ID",
                                                    "HERDR_WORKSPACE_ID", "TMUX_PANE", "TMUX")}
        os.environ["DESKWIDGETS_HOME"] = self.home
        os.environ["DESKWIDGETS_DRY_RUN"] = "1"
        os.environ["DESKWIDGETS_NO_OS_NOTIFY"] = "1"
        os.environ["DESKWIDGETS_CAL_WAIT"] = "0"
        os.environ.pop("DESKWIDGETS_ROLE", None)
        # Tests may run inside herdr/tmux: no real pane is ever the origin unless a test sets one.
        for k in ("HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "TMUX_PANE", "TMUX"):
            os.environ.pop(k, None)

    def tearDown(self):
        for k, v in self._env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.home, ignore_errors=True)

    def write_json(self, name, obj):
        with open(os.path.join(self.home, name), "w", encoding="utf-8") as f:
            json.dump(obj, f)

    def read_json(self, name):
        with open(os.path.join(self.home, name), encoding="utf-8") as f:
            return json.load(f)

    def init_audit(self):
        self.write_json("audit.json", {"title": "Tasks", "items": [
            {"id": "1", "area": "Docs", "task": "Write the guide", "priority": "Tinggi", "status": "belum",
             "estimateMin": 30},
            {"id": "2", "area": "App", "task": "Fix the button", "priority": "Sedang", "status": "review",
             "estimateMin": 20, "pr": "app#12"},
        ]})
        self.write_json("config.json", {"version": 2, "org": "my-org", "default": "my-app", "repos": [
            {"owner": "my-org", "name": "my-app", "label": "app"},
            {"owner": "other-org", "name": "site", "label": "web"}],
            "terminal": {"backend": "tmux", "target": "pm:0.0"}})


class ServerTest(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        from deskwidgets import server
        self.server_mod = server
        self.srv, self.hub = server.make_server("127.0.0.1", 0, token="test-token-123", interval=0.1)
        self.port = self.srv.server_address[1]
        self.hub.start()
        self.thread = threading.Thread(target=self.srv.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.srv.shutting_down.set()
        self.hub.stop()
        self.srv.shutdown()
        self.srv.server_close()
        DataDirTest.tearDown(self)

    def request(self, method, path, body=None, token=True, headers=None, raw=None, ctype=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        h = {"Host": "127.0.0.1:%d" % self.port}
        if token:
            h["X-DeskWidgets-Token"] = "test-token-123" if token is True else token
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            h["Content-Type"] = "application/json"
        if raw is not None:
            data = raw
            h["Content-Type"] = ctype or "application/octet-stream"
        h.update(headers or {})
        c.request(method, path, body=data, headers=h)
        r = c.getresponse()
        payload = r.read()
        c.close()
        try:
            obj = json.loads(payload.decode()) if payload and "json" in (r.getheader("Content-Type") or "") else payload
        except ValueError:
            obj = payload
        return r.status, obj, r
