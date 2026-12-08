"""`deskctl serve --mobile` on the same Wi-Fi: this computer's LAN addresses, the TLS certificate the phone pins,
and the Bonjour announcement. Stdlib only.

TLS: a self-signed EC P-256 certificate made once with the system's `openssl` (macOS ships /usr/bin/openssl, so no
pip package and no Security framework code; Windows needs an openssl in PATH). Files in the data folder:
    mobile-tls.crt   PEM certificate; its SHA-256 (of the DER bytes) is the `fp` in the QR code and the pair answer
    mobile-tls.key   private key, mode 600
Deleting both makes a new certificate at the next start; paired phones then have to pair again.

Bonjour: `dns-sd -R` publishes `_deskwidgets._tcp` with TXT name=<computer>, fp=<sha256>, while the server runs.
"""

import contextlib
import hashlib
import ipaddress
import os
import re
import shutil
import socket
import ssl
import subprocess
import tempfile

from . import core

SERVICE = "_deskwidgets._tcp"
_PRIVATE = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
_CLIENTS = _PRIVATE + [ipaddress.ip_network(n) for n in ("100.64.0.0/10", "169.254.0.0/16", "127.0.0.0/8")]
_LAN_IFACE = re.compile(r"^(en|eth|wl)")          # Wi-Fi / Ethernet; not VPN (utun), bridges or VM interfaces


def _ip(s):
    try:
        return ipaddress.ip_address(s)
    except ValueError:
        return None


def is_private(ip):
    """A home / office network address (RFC 1918)."""
    a = _ip(ip)
    return a is not None and any(a in n for n in _PRIVATE)


def client_allowed(ip):
    """Who may talk to a network listener at all: the same network or the tailnet, never a public address (so a
    router that forwards a port here still gets nothing)."""
    a = _ip(str(ip).split("%")[0])
    if a is not None and getattr(a, "ipv4_mapped", None):
        a = a.ipv4_mapped
    return a is not None and any(a in n for n in _CLIENTS)


def parse_ifconfig(out):
    """Private IPv4 addresses of the Wi-Fi / Ethernet interfaces in `ifconfig` output."""
    found, iface = [], ""
    for line in out.splitlines():
        m = re.match(r"^([A-Za-z0-9_.-]+?):?\s", line)
        if m:
            iface = m.group(1)
            continue
        m = re.match(r"^\s+inet (?:addr:)?(\d+\.\d+\.\d+\.\d+)", line)
        if m and _LAN_IFACE.match(iface) and is_private(m.group(1)) and m.group(1) not in found:
            found.append(m.group(1))
    return found


def _default_route_ip():
    """The address this computer would use to reach the internet. A UDP connect sends no packet."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))
        return s.getsockname()[0]
    except OSError:
        return ""
    finally:
        s.close()


def lan_ips():
    """LAN addresses to listen on, the one of the default route first. DESKWIDGETS_LAN_IP overrides
    (comma-separated, or "none")."""
    env = (os.environ.get("DESKWIDGETS_LAN_IP") or "").strip()
    if env:
        return [] if env.lower() == "none" else [x.strip() for x in env.split(",") if x.strip()]
    default = _default_route_ip()
    st, out = None, ""
    for exe in ("/sbin/ifconfig", "ifconfig"):
        st, out, _ = core._run_quiet([exe], timeout=3)
        if st == 0:
            break
    if st == 0:
        ips = parse_ifconfig(out)
    else:                                           # no ifconfig (Windows, minimal Linux)
        ips = [default] if is_private(default) else []
    return sorted(ips, key=lambda ip: ip != default)[:2]


def local_hostname():
    """The Bonjour name of this computer ("MacBook-Air.local"), or ""."""
    name = ""
    if core.platform_name() == "darwin":
        st, out, _ = core._run_quiet(["/usr/sbin/scutil", "--get", "LocalHostName"], timeout=2)
        name = out.strip() if st == 0 else ""
    name = name or socket.gethostname().split(".")[0]
    return (name + ".local") if re.fullmatch(r"[A-Za-z0-9-]{1,63}", name) else ""


# ---------------------------------------------------------------------------------------------------------
# TLS certificate


def cert_paths():
    return core.path("mobile-tls.crt"), core.path("mobile-tls.key")


def openssl_exe():
    env = os.environ.get("DESKWIDGETS_OPENSSL")
    if env:
        return env
    if os.path.exists("/usr/bin/openssl"):
        return "/usr/bin/openssl"
    return shutil.which("openssl") or ""


def fingerprint():
    """SHA-256 (64 hex digits) of the certificate in the data folder, or "" when there is none."""
    try:
        with open(cert_paths()[0], encoding="ascii") as f:
            der = ssl.PEM_cert_to_DER_cert(f.read().strip())
    except (OSError, ValueError, UnicodeDecodeError):
        return ""
    return hashlib.sha256(der).hexdigest()


def _context(crt, key):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    if hasattr(ssl, "TLSVersion"):
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(crt, key)
    return ctx


def _make_cert(crt, key):
    exe = openssl_exe()
    if not exe:
        raise core.DeskError("openssl tidak ditemukan; sertifikat HTTPS untuk HP tidak bisa dibuat")
    core.ensure_dir()
    with tempfile.TemporaryDirectory(dir=core.data_dir(), prefix=".tls-") as d:     # the folder is mode 700
        k, c, cnf = os.path.join(d, "key"), os.path.join(d, "crt"), os.path.join(d, "cnf")
        with open(cnf, "w", encoding="ascii") as f:
            f.write("[req]\ndistinguished_name=dn\n[dn]\n")
        for argv in ([exe, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", k],
                     [exe, "req", "-new", "-x509", "-sha256", "-key", k, "-days", "3650", "-config", cnf,
                      "-subj", "/CN=DeskWidgets", "-out", c]):
            st, _, err = core._run_quiet(argv, timeout=20)
            if st != 0:
                raise core.DeskError("openssl gagal membuat sertifikat: %s" % (err.strip()[:300] or st))
        os.chmod(k, 0o600)
        os.replace(k, key)
        os.replace(c, crt)


def ensure_cert():
    """(ssl context, fingerprint). Creates the certificate the first time (or when it cannot be loaded)."""
    crt, key = cert_paths()
    with core.locked():
        try:
            ctx = _context(crt, key)
        except (OSError, ssl.SSLError):
            _make_cert(crt, key)
            ctx = _context(crt, key)
        with contextlib.suppress(OSError):
            os.chmod(key, 0o600)
    return ctx, fingerprint()


# ---------------------------------------------------------------------------------------------------------
# Bonjour

# The shell kills dns-sd when its stdin closes, which also happens if this process is killed without cleaning up.
_WATCH = '"$@" >/dev/null 2>&1 & child=$!; cat >/dev/null; kill "$child" 2>/dev/null'


def bonjour_argv(port, name, fp):
    return ["/usr/bin/dns-sd", "-R", name[:60], SERVICE, "local", str(int(port)), "txtvers=1", "name=" + name[:60],
            "fp=" + fp]


def bonjour_start(port, name, fp):
    """Announce the server on the local network; returns a handle for bonjour_stop, or None (not macOS)."""
    if os.environ.get("DESKWIDGETS_NO_BONJOUR") == "1" or not os.path.exists("/usr/bin/dns-sd"):
        return None
    try:
        return subprocess.Popen(["/bin/sh", "-c", _WATCH, "sh"] + bonjour_argv(port, name, fp),
                                stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        return None


def bonjour_stop(proc):
    if proc is None:
        return
    try:
        proc.stdin.close()
        proc.wait(timeout=5)
    except (OSError, subprocess.SubprocessError):
        proc.kill()
