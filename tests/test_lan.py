"""`deskctl serve --mobile` on the local network: addresses, TLS certificate, who is let in, QR link, Bonjour."""

import contextlib
import hashlib
import http.client
import io
import json
import os
import signal
import socket
import ssl
import stat
import subprocess
import sys
import time
import unittest

from helpers import DESKCTL, DataDirTest, ServerTest

from deskwidgets import lan, mobile, server

IFCONFIG = """lo0: flags=8049<UP,LOOPBACK> mtu 16384
\tinet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP,BROADCAST> mtu 1500
\tinet6 fe80::1%en0 prefixlen 64
\tinet 192.168.1.27 netmask 0xffffff00 broadcast 192.168.1.255
en5: flags=8863<UP,BROADCAST> mtu 1500
\tinet 8.8.4.4 netmask 0xffffff00
bridge100: flags=8863<UP,BROADCAST> mtu 1500
\tinet 192.168.64.1 netmask 0xffffff00
utun5: flags=8051<UP,POINTOPOINT> mtu 1280
\tinet 100.93.224.86 --> 100.93.224.86 netmask 0xffffffff
utun6: flags=8051<UP,POINTOPOINT> mtu 1380
\tinet 10.8.0.2 --> 10.8.0.1 netmask 0xffffffff
wlan0: flags=4163<UP,BROADCAST> mtu 1500
        inet 172.20.10.4  netmask 255.255.255.240
"""


def get(ip, port, path, headers=None, method="GET", body=None):
    """HTTPS request the way the app does it: no CA, the certificate is pinned. → (status, json, fingerprint)."""
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    c = http.client.HTTPSConnection(ip, port, timeout=10, context=ctx)
    c.connect()
    fp = hashlib.sha256(c.sock.getpeercert(binary_form=True)).hexdigest()
    h = {"Host": "%s:%d" % (ip, port)}
    h.update(headers or {})
    if body is not None:
        h["Content-Type"] = "application/json"
        body = json.dumps(body).encode()
    c.request(method, path, body=body, headers=h)
    r = c.getresponse()
    raw = r.read()
    c.close()
    return r.status, json.loads(raw.decode()) if raw else None, fp


class AddressTest(unittest.TestCase):
    def test_only_private_wifi_and_ethernet_addresses(self):
        self.assertEqual(lan.parse_ifconfig(IFCONFIG), ["192.168.1.27", "172.20.10.4"])

    def test_public_clients_are_not_allowed(self):
        for ip in ("192.168.1.9", "10.0.0.3", "172.31.255.1", "100.101.102.103", "127.0.0.1", "169.254.3.4",
                   "::ffff:192.168.1.9"):
            self.assertTrue(lan.client_allowed(ip), ip)
        for ip in ("8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700::1111", "::ffff:8.8.8.8", "nonsense"):
            self.assertFalse(lan.client_allowed(ip), ip)

    def test_serve_refuses_a_public_or_wildcard_host(self):
        for host in ("0.0.0.0", "8.8.8.8", "::"):
            p = subprocess.run([sys.executable, DESKCTL, "serve", "--mobile", "--host", host, "--port", "0"],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
            self.assertEqual(p.returncode, 2, host)
            self.assertIn(b"only listens on a LAN or Tailscale address", p.stderr)

    def test_pair_url_fits_the_qr_code(self):
        url = mobile.pair_url(47823, "123456", "é" * 40, ["192.168.100.100", "192.168.101.101"], "100.100.100.100",
                              "a" * 64)
        self.assertLessEqual(len(url), mobile.QR_MAX)
        for part in ("host=192.168.100.100&", "lan=192.168.100.100,192.168.101.101", "ts=100.100.100.100",
                     "fp=" + "a" * 64):
            self.assertIn(part, url)
        only_ts = mobile.pair_url(47823, "123456", "Mac", [], "100.100.100.100", "a" * 64)
        self.assertIn("host=100.100.100.100&", only_ts)
        self.assertNotIn("lan=", only_ts)


@unittest.skipUnless(lan.openssl_exe(), "no openssl")
class CertTest(DataDirTest):
    def test_made_once_and_the_key_is_private(self):
        self.assertEqual(lan.fingerprint(), "")
        _, fp = lan.ensure_cert()
        self.assertRegex(fp, r"^[0-9a-f]{64}$")
        crt, key = lan.cert_paths()
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(os.stat(key).st_mode), 0o600)
            os.chmod(key, 0o644)
        self.assertEqual(lan.ensure_cert()[1], fp)              # kept, and made private again
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(os.stat(key).st_mode), 0o600)
        self.assertEqual([n for n in os.listdir(self.home) if n.startswith(".tls-")], [])
        os.remove(key)
        self.assertNotEqual(lan.ensure_cert()[1], fp)           # unusable → a new one


@unittest.skipUnless(lan.openssl_exe(), "no openssl")
class RemoteListenerTest(ServerTest):
    def setUp(self):
        ServerTest.setUp(self)
        self.srv.mobile_api = True
        self.init_audit()
        ctx, self.fp = lan.ensure_cert()
        self.remote = server.add_remote(self.srv, "127.0.0.1", ctx, port=0, names=("Mac-Test.local",))
        self.remote.start()
        self.rport = self.remote.server_address[1]

    def tearDown(self):
        self.remote.stop()
        ServerTest.tearDown(self)

    def test_https_with_the_pinned_certificate_and_mobile_api_only(self):
        st, r, fp = get("127.0.0.1", self.rport, "/api/health")
        self.assertEqual((st, fp), (200, self.fp))
        code = mobile.pair_start()["code"]
        st, r, _ = get("127.0.0.1", self.rport, "/api/mobile/pair", method="POST",
                       body={"code": code, "deviceName": "HP", "platform": "ios"})
        self.assertEqual((st, r["fp"]), (200, self.fp))
        auth = {"Authorization": "Bearer " + r["deviceToken"]}
        st, h, _ = get("127.0.0.1", self.rport, "/api/mobile/home", auth)
        self.assertEqual((st, h["connection"]["fp"]), (200, self.fp))
        # never the web UI or its API, even with the web token and even from this computer
        for path in ("/", "/api/state"):
            self.assertEqual(get("127.0.0.1", self.rport, path, {"X-DeskWidgets-Token": "test-token-123"})[0], 403, path)

    def test_other_hosts_and_origins_are_refused(self):
        port = self.rport
        for host in ("evil.example:%d" % port, "localhost:%d" % port, "192.168.9.9:%d" % port, "127.0.0.1:1"):
            self.assertEqual(get("127.0.0.1", port, "/api/health", {"Host": host})[0], 403, host)
        self.assertEqual(get("127.0.0.1", port, "/api/health", {"Host": "mac-test.local:%d" % port})[0], 200)
        self.assertEqual(get("127.0.0.1", port, "/api/health", {"Origin": "http://evil.example"})[0], 403)

    def test_public_clients_and_plain_http_get_nothing(self):
        self.assertFalse(self.remote.verify_request(None, ("203.0.113.5", 5000)))
        self.assertTrue(self.remote.verify_request(None, ("192.168.1.50", 5000)))
        s = socket.create_connection(("127.0.0.1", self.rport), timeout=10)
        s.sendall(b"GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        try:
            self.assertNotIn(b"200 OK", s.recv(1000))
        except OSError:
            pass
        s.close()
        self.assertEqual(get("127.0.0.1", self.rport, "/api/health")[0], 200)    # still serving

    def test_a_silent_client_does_not_block_others(self):
        s = socket.create_connection(("127.0.0.1", self.rport), timeout=10)     # no TLS handshake
        try:
            self.assertEqual(get("127.0.0.1", self.rport, "/api/health")[0], 200)
        finally:
            s.close()


@unittest.skipUnless(lan.openssl_exe(), "no openssl")
class NetworkTest(ServerTest):
    def test_follows_the_addresses_and_writes_the_server_info(self):
        os.environ["DESKWIDGETS_NO_BONJOUR"] = "1"
        found = {"lan": [], "tailscale": ""}
        ctx, fp = lan.ensure_cert()
        net = server.Network(self.srv, ctx, fp, lambda: found)
        try:
            net.sync()
            self.assertEqual(net.listeners, {})
            found = {"lan": ["203.0.113.77"], "tailscale": ""}      # not an address of this computer: skipped
            with contextlib.redirect_stderr(io.StringIO()):
                net.sync()
            self.assertEqual((net.listeners, self.srv.extra), ({}, []))
        finally:
            net.stop()
            os.environ.pop("DESKWIDGETS_NO_BONJOUR", None)

    @unittest.skipUnless(os.name == "posix" and lan.lan_ips(), "no LAN address")
    def test_opens_and_closes_a_listener_as_the_address_comes_and_goes(self):
        os.environ["DESKWIDGETS_NO_BONJOUR"] = "1"
        ip = lan.lan_ips()[0]
        found = {"lan": [ip], "tailscale": ""}
        ctx, fp = lan.ensure_cert()
        net = server.Network(self.srv, ctx, fp, lambda: found)
        try:
            net.sync()
            self.assertEqual(get(ip, self.port, "/api/health")[0], 200)
            self.assertEqual(mobile.server_info()["lan"], [ip])
            found = {"lan": [], "tailscale": ""}                    # left the Wi-Fi
            net.sync()
            self.assertEqual((net.listeners, self.srv.extra, mobile.server_info()["lan"]), ({}, [], []))
            with self.assertRaises(OSError):
                get(ip, self.port, "/api/health")
        finally:
            net.stop()
            os.environ.pop("DESKWIDGETS_NO_BONJOUR", None)

    def test_bonjour_announcement(self):
        argv = lan.bonjour_argv(47823, "MacBook Fairuz", "ab" * 32)
        self.assertEqual(argv[1:6], ["-R", "MacBook Fairuz", "_deskwidgets._tcp", "local", "47823"])
        self.assertIn("name=MacBook Fairuz", argv)
        self.assertIn("fp=" + "ab" * 32, argv)


def free_port(*hosts):
    """A port that is free on every host: one picked on 127.0.0.1 alone may be taken on the LAN address."""
    for attempt in range(20):
        socks = [socket.socket() for _ in hosts]
        try:
            port = 0
            for s, host in zip(socks, hosts):
                s.bind((host, port))
                port = s.getsockname()[1]
            return port
        except OSError:
            if attempt == 19:
                raise
        finally:
            for s in socks:
                s.close()


@unittest.skipUnless(lan.openssl_exe() and os.name == "posix" and lan.lan_ips(), "no LAN address")
class LanServeTest(DataDirTest):
    """The real command on this computer's LAN address, for a few seconds (no Bonjour, no Tailscale)."""

    def test_listens_on_the_lan_with_tls(self):
        ip = lan.lan_ips()[0]
        port = free_port("127.0.0.1", ip)
        # a Tailscale address that is not this computer's: it cannot be bound, so only the LAN listener starts
        env = dict(os.environ, DESKWIDGETS_NO_BONJOUR="1", DESKWIDGETS_LAN_IP=ip,
                   DESKWIDGETS_TAILSCALE_IP="100.101.102.103")
        errors = os.path.join(self.home, "serve.err")                 # why a listener did not start
        with open(errors, "wb") as err:
            p = subprocess.Popen([sys.executable, DESKCTL, "serve", "--mobile", "--port", str(port)], env=env,
                                 stdout=subprocess.PIPE, stderr=err)
        try:
            self.assertEqual(p.stdout.readline().strip(), b"DESKWIDGETS_READY http://127.0.0.1:%d" % port)
            line = p.stdout.readline().strip().decode()
            with open(errors, encoding="utf-8", errors="replace") as err:
                self.assertEqual(line, "DESKWIDGETS_MOBILE https://%s:%d" % (ip, port), err.read())
            st, _, fp = get(ip, port, "/api/health")
            self.assertEqual((st, fp), (200, lan.fingerprint()))
            self.assertEqual(get(ip, port, "/api/state")[0], 403)
            for _ in range(100):
                if mobile.server_info():
                    break
                time.sleep(0.05)
            info = self.read_json("mobile-server.json")
            self.assertEqual((info["host"], info["lan"], info["port"], info["fp"]), (ip, [ip], port, fp))
        finally:
            p.send_signal(signal.SIGTERM)
            p.wait(timeout=15)
            p.stdout.close()
        self.assertFalse(os.path.exists(os.path.join(self.home, "mobile-server.json")))


if __name__ == "__main__":
    unittest.main()
