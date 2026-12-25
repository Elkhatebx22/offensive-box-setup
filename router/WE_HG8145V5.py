#!/usr/bin/env python3
import argparse
import base64
import fcntl
import getpass
import http.client
import http.cookiejar
import io
import ipaddress
import json
import logging
from logging.handlers import RotatingFileHandler
import os
import pathlib
import re
import select
import shutil
import ssl
import stat
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tty
import urllib.error
import urllib.parse
import urllib.request
import urllib.response

DEFAULT_HOST = "https://192.168.100.1"
DEFAULT_USER = "YOUR_USERNAME"
DEFAULT_PASSWORD = "YOUR_PASSWORD"
EXPECTED_MODEL = "HG8145V5"
PON_STATE_LABELS = {
    "O1": "Initial",
    "O2": "Standby",
    "O3": "Serial number",
    "O4": "Ranging",
    "O5": "Operational",
    "O6": "Interrupted",
    "O7": "Emergency stop",
}
CGNAT_NET = ipaddress.ip_network("100.64.0.0/10")
WAN_DOMAIN_RE = re.compile(
    r"^InternetGatewayDevice\.WANDevice\.\d+\.WANConnectionDevice\.\d+\.WANPPPConnection\.\d+$"
)
HISTORY_MAX_LINES = 200
LOG_MAX_BYTES = 1_000_000
LOG_BACKUP_COUNT = 3
READONLY_REQUEST_PACE_SECONDS = 0.35
READONLY_SESSION_RETRY_DELAY_SECONDS = 1.5
MAX_KEEPALIVE_RESPONSE_BYTES = 8_000_000

RESET_OBJECT = "InternetGatewayDevice.X_HW_DEBUG.SMP.DM.ResetBoard"
REBOOT_TARGETS = (
    (
        "/html/ssmp/reset/reset.asp",
        f"/html/ssmp/reset/set.cgi?x={RESET_OBJECT}&RequestFile=html/ssmp/reset/reset.asp",
    ),
    (
        "/html/ssmp/fireware/firmware.asp",
        f"/html/ssmp/fireware/set.cgi?x={RESET_OBJECT}&RequestFile=html/ssmp/fireware/firmware.asp",
    ),
)
WAN_PAGE = "/html/bbsp/wan/wan.asp"
WAN_DYNAMIC_INFO = "/html/bbsp/common/wan_dynamicinfo.asp"
DEVICE_INFO_PATH = "/html/ssmp/deviceinfo/deviceinfo.asp"
OPTIC_INFO_PATH = "/html/amp/opticinfo/opticinfo.asp"
WLAN_INFO_PATH = "/html/amp/wlaninfo/wlaninfo.asp"
USER_DEVICE_INFO_PATH = "/html/bbsp/userdevinfo/userdetdevinfo.asp"
DHCP_STATIC_PATH = "/html/bbsp/dhcpstatic/dhcpstatic_tedata.asp"
WLAN_MAC_FILTER_PATH = "/html/bbsp/wlanmacfilter/wlanmacfilter.asp"
WLAN_MAC_FILTER_REQUEST_FILE = "html/bbsp/wlanmacfilter/wlanmacfilter.asp"
WLAN_MAC_FILTER_ROOT = "InternetGatewayDevice.X_HW_Security"
WLAN_MAC_FILTER_RULE_ROOT = "InternetGatewayDevice.X_HW_Security.WLANMacFilter"
WLAN_MAC_FILTER_MAX_RULES = 32
MAC_ADDRESS_RE = re.compile(r"^[0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5}$")
WLAN_SSID_RE = re.compile(r"^(?:SSID-?)?(\d+)$", re.IGNORECASE)
SYSFS_NET_PATH = pathlib.Path("/sys/class/net")
LOGIN_TOKEN_PATH = "/asp/GetRandCount.asp"
CSRF_TOKEN_PATH = "/html/ssmp/common/GetRandToken.asp"
LOGOUT_PATH = "/logout.cgi?RequestFile=html/logout.html"

IP_CHECK_URLS = (
    "https://2ip.io/",
    "https://api.ipify.org",
    "https://ifconfig.me/ip",
)

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
CONFIG_DIR = pathlib.Path(
    os.environ.get("XDG_CONFIG_HOME", pathlib.Path.home() / ".config")
).expanduser()
ENV_FILE = pathlib.Path(
    os.environ.get("ROTATE_IP_ENV_FILE", CONFIG_DIR / "rotate-ip" / ".env")
).expanduser()
STATE_DIR = pathlib.Path(
    os.environ.get("ROTATE_IP_STATE_DIR")
    or (pathlib.Path(os.environ.get("XDG_STATE_HOME", pathlib.Path.home() / ".local" / "state")) / "rotate-ip")
).expanduser()
DEFAULT_LOG_FILE = str(STATE_DIR / "router.log")
HISTORY_FILE = STATE_DIR / "ip_history.txt"
LOCK_FILE = STATE_DIR / "router.lock"
DEFAULT_CA_CERT = CONFIG_DIR / "home-router-tls" / "ca.crt"
CONFIGURED_CA_CERT: pathlib.Path | None = None
ALLOWED_ENV_KEYS = frozenset({"ROUTER_USER", "ROUTER_PASS", "ROUTER_LOG_FILE", "ROUTER_CA_CERT"})

logger = logging.getLogger("router")

# ANSI colors (enabled only on interactive terminals)
USE_COLOR = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None

ANSI_OSC_RE = re.compile(r"(?:\x1b\]|\x9d).*?(?:\x07|\x1b\\|\x9c|$)", re.DOTALL)
ANSI_CSI_RE = re.compile(r"(?:\x1b\[|\x9b)[0-?]*[ -/]*[@-~]")
ANSI_ESC_SEQUENCE_RE = re.compile(r"\x1b[ -/]*[0-~]")
WHITESPACE_RE = re.compile(r"\s+")


def sanitize_display_text(raw: object) -> str:
    """Return router-derived text safe for terminals, prompts, and logs.

    Strips ANSI CSI/OSC escape sequences and C0/C1 control characters, then
    normalizes runs of whitespace to a single space. This is display-only:
    sanitize_rule_name() keeps its separate behavior for names written to the
    router.
    """
    if raw is None:
        return ""
    text = str(raw)
    if not text:
        return ""
    text = ANSI_OSC_RE.sub("", text)
    text = ANSI_CSI_RE.sub("", text)
    text = ANSI_ESC_SEQUENCE_RE.sub("", text)
    text = text.replace("\x1b", "")
    cleaned: list[str] = []
    for char in text:
        code = ord(char)
        if char in ("\t", "\n", "\r", "\v", "\f") or code == 0x85:
            cleaned.append(" ")
        elif code < 0x20 or 0x7F <= code <= 0x9F:
            continue
        else:
            cleaned.append(char)
    return WHITESPACE_RE.sub(" ", "".join(cleaned)).strip()


class DisplaySanitizingFilter(logging.Filter):
    """Sanitize every routed log record before handlers format or write it."""

    def filter(self, record: logging.LogRecord) -> bool:
        original = record.getMessage()
        sanitized = sanitize_display_text(original)
        if sanitized != original or record.args:
            record.msg = sanitized
            record.args = ()
        return True


def sanitize_display_payload(value: object) -> object:
    """Return a display-safe deep copy of a router report for JSON output."""
    if isinstance(value, str):
        return sanitize_display_text(value)
    if isinstance(value, dict):
        return {
            (sanitize_display_text(key) if isinstance(key, str) else key):
            sanitize_display_payload(item)
            for key, item in value.items()
        }
    if isinstance(value, list):
        return [sanitize_display_payload(item) for item in value]
    if isinstance(value, tuple):
        return tuple(sanitize_display_payload(item) for item in value)
    return value


logger.addFilter(DisplaySanitizingFilter())


def color(text: str, code: str) -> str:
    return f"\033[{code}m{text}\033[0m" if USE_COLOR else text


def child_env() -> dict[str, str]:
    """Environment for child processes, with router credential variables removed."""
    return {key: value for key, value in os.environ.items() if key not in ALLOWED_ENV_KEYS}


def notify(title: str, message: str) -> None:
    if shutil.which("notify-send"):
        safe_title = sanitize_display_text(title)
        safe_message = sanitize_display_text(message)
        try:
            subprocess.Popen(
                ["notify-send", safe_title, safe_message],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                env=child_env(),
            )
        except Exception:
            pass


def load_env_file(path: pathlib.Path) -> dict[str, str]:
    """Load whitelisted ROUTER_* settings from a private (0600) .env file.

    Values are returned rather than exported into os.environ so router
    credentials are not inherited by child processes.
    """
    values: dict[str, str] = {}
    if not path.exists() and not path.is_symlink():
        return values
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        logger.warning("Refusing to load %s: %s", path, exc)
        return values
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            logger.warning("Refusing to load %s: not a regular file.", path)
            return values
        if st.st_uid != os.getuid():
            logger.warning(
                "Refusing to load %s: owned by uid %d, expected %d.",
                path,
                st.st_uid,
                os.getuid(),
            )
            return values
        if st.st_mode & 0o077:
            logger.warning(
                "Refusing to load %s: permissions %04o allow group/other access; run: chmod 600 %s",
                path,
                stat.S_IMODE(st.st_mode),
                path,
            )
            return values
        with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as fh:
            fd = -1
            lines = fh.read(65536).splitlines()
    except Exception as exc:
        logger.warning("Could not read %s: %s", path, exc)
        return values
    finally:
        if fd >= 0:
            os.close(fd)

    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip().strip("'\"")
        if key not in ALLOWED_ENV_KEYS:
            logger.warning("Ignoring unsupported key in %s: %s", path, key)
            continue
        values[key] = val
    return values


def resolve_setting(env_values: dict[str, str], key: str, default: str | None = None) -> str | None:
    """Resolve a setting with process env taking precedence over .env values."""
    value = os.environ.get(key)
    if value is None:
        value = env_values.get(key)
    if value is None or value == "":
        return default
    return value


def is_plausible_public_ip(addr: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    """Accept globally routable addresses plus carrier-grade NAT (100.64.0.0/10)."""
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
        addr = addr.ipv4_mapped
    if isinstance(addr, ipaddress.IPv4Address) and addr in CGNAT_NET:
        return True
    return not (
        addr.is_private
        or addr.is_loopback
        or addr.is_link_local
        or addr.is_multicast
        or addr.is_unspecified
        or addr.is_reserved
        or getattr(addr, "is_site_local", False)
    )


def check_latency_ms(hosts: tuple[str, ...] = ("1.1.1.1", "8.8.8.8")) -> tuple[str, float] | None:
    """Run a quick single ICMP ping to verify internet latency after reconnect."""
    if not shutil.which("ping"):
        return None
    for host in hosts:
        try:
            proc = subprocess.run(
                ["ping", "-c", "1", "-W", "2", host],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=4,
                env=child_env(),
            )
            if proc.returncode == 0:
                m = re.search(r"time=([\d.]+)\s*ms", proc.stdout)
                if m:
                    return host, float(m.group(1))
        except Exception:
            continue
    return None


def format_uptime(seconds: int) -> str:
    days, rem = divmod(max(0, seconds), 86400)
    hours, rem = divmod(rem, 3600)
    mins, secs = divmod(rem, 60)
    if days > 0:
        return f"{days}d {hours}h {mins}m"
    if hours > 0:
        return f"{hours}h {mins}m {secs}s"
    return f"{mins}m {secs}s"


def format_duration(seconds: float) -> str:
    """Format an elapsed duration as whole seconds (no decimal places)."""
    total = max(0, int(seconds))
    if total < 1:
        return "<1s"
    return f"{total}s"


def format_elapsed_clock(seconds: float) -> str:
    total = max(0, int(seconds))
    hours, rem = divmod(total, 3600)
    minutes, secs = divmod(rem, 60)
    if hours:
        return f"{hours}:{minutes:02d}:{secs:02d}"
    return f"{minutes:02d}:{secs:02d}"


def format_boot_time(uptime_s: int, now: float | None = None) -> str:
    reference = time.time() if now is None else now
    boot_at = max(0.0, reference - max(0, uptime_s))
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(boot_at))


JS_CALL_RE = re.compile(
    r"""new\s+([A-Za-z_]\w*)\s*\(\s*((?:(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\s*,?\s*)*)\)"""
)
JS_STRING_RE = re.compile(
    r"""("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')"""
)
JS_FUNCTION_RE = re.compile(r"function\s+([A-Za-z_]\w*)\s*\(([^)]*)\)")
JS_ESCAPE_RE = re.compile(r"\\x([0-9a-fA-F]{2})|\\(.)", re.S)
SECRET_FIELD_RE = re.compile(
    r"pass|psk|kpp|key|secret|pwd|token|pin|serial|specsn|user|ssid", re.I
)


def js_unescape(raw: str) -> str:
    """Decode JS string escapes such as \\x5f and \\" to plain text."""

    def replace(match: re.Match[str]) -> str:
        if match.group(1):
            return chr(int(match.group(1), 16))
        char = match.group(2)
        return {
            "n": "\n",
            "r": "\r",
            "t": "\t",
            "b": "\b",
            "f": "\f",
            "v": "\v",
            "0": "\0",
        }.get(char, char)

    text = JS_ESCAPE_RE.sub(replace, raw)
    try:
        # Router pages are UTF-8 but JS \\xNN escapes often encode UTF-8 bytes.
        return text.encode("latin-1").decode("utf-8")
    except (UnicodeEncodeError, UnicodeDecodeError):
        return text


def js_string_values(raw: str) -> list[str]:
    """Decode single- or double-quoted JS string arguments in order."""
    return [js_unescape(token[1:-1]) for token in JS_STRING_RE.findall(raw)]


def is_secret_field(name: str) -> bool:
    lowered = name.lower()
    return bool(SECRET_FIELD_RE.search(name)) or lowered.endswith("sn")


def mask_secret_fields(row: dict[str, str]) -> dict[str, str]:
    return {
        key: ("***" if is_secret_field(key) else value)
        for key, value in row.items()
    }


def parse_js_objects(
    html: str,
    extra_sources: tuple[str, ...] = (),
) -> dict[str, list[dict[str, str]]]:
    """Parse `new Ctor("...", ...)` calls using `function Ctor(...)` signatures.

    Values are JS-unescaped and fields that look like credentials/identifiers are
    always masked with `***`. Duplicate objects sharing a domain are collapsed.
    """
    signatures: dict[str, list[str]] = {}
    for source in (*extra_sources, html):
        for name, arglist in JS_FUNCTION_RE.findall(source):
            fields = [arg.strip() for arg in arglist.split(",") if arg.strip()]
            if fields:
                signatures[name] = fields

    objects: dict[str, list[dict[str, str]]] = {}
    seen: set[object] = set()
    for name, arg_string in JS_CALL_RE.findall(html):
        fields = signatures.get(name)
        if not fields:
            continue
        values = [value.strip() for value in js_string_values(arg_string)]
        if not values:
            continue
        row = mask_secret_fields(dict(zip(fields, values)))
        key: object = (
            name,
            row.get("domain") or row.get("Domain") or tuple(row.items()),
        )
        if key in seen:
            continue
        seen.add(key)
        objects.setdefault(name, []).append(row)
    return objects


def extract_js_var(html: str, name: str) -> str | None:
    pattern = (
        rf"\bvar\s+{re.escape(name)}\s*=\s*"
        r"(?:'([^']*)'|\"([^\"]*)\"|([^;\n]+))"
    )
    match = re.search(pattern, html)
    if not match:
        return None
    value = next((group for group in match.groups() if group is not None), "")
    return js_unescape(value.strip())


def int_or_none(value: object) -> int | None:
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return None


class RouterSessionError(RuntimeError):
    """Read-only page fetch failed because the router session was rejected/expired."""


class UnsupportedRouterModelError(RuntimeError):
    """Raised when the router does not report the expected HG8145V5 model."""


def looks_like_login_page(html: str) -> bool:
    head = html[:50_000].lower()
    if 'name="username"' in head or "name='username'" in head:
        return True
    if "errloginlocknum" in head or "logintimes" in head:
        return True
    return bool(re.search(r"<form[^>]*action=[\"']?[^\"'>]*login\.cgi", head))


def router_session_busy_message(exc: object) -> str:
    return (
        f"Router web session was replaced or temporarily busy ({exc}); "
        "close other router admin sessions/commands and retry."
    )


def fetch_router_page(
    opener: urllib.request.OpenerDirector,
    base: str,
    path: str,
    referer: str = "/index.asp",
    timeout: float = 15,
) -> str:
    req = urllib.request.Request(f"{base}{path}", method="GET")
    req.add_header("Referer", f"{base}{referer}")
    try:
        with opener.open(req, timeout=timeout) as resp:
            status = int(getattr(resp, "status", 200))
            if status in (401, 403):
                raise RouterSessionError(f"HTTP {status}")
            if status >= 400:
                raise RuntimeError(f"HTTP {status}")
            body = resp.read(3_000_000).decode("utf-8", errors="ignore")
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise RouterSessionError(f"HTTP {exc.code} {exc.reason}") from exc
        raise
    if looks_like_login_page(body):
        raise RouterSessionError("login page returned (session expired)")
    return body


class RouterReadSession:
    """Paced read-only fetcher that can recover once from a replaced session."""

    def __init__(
        self,
        opener: urllib.request.OpenerDirector,
        cj: http.cookiejar.CookieJar,
        base: str,
        username: str,
        password: str,
    ) -> None:
        self.opener = opener
        self.cj = cj
        self.base = base
        self.username = username
        self.password = password
        self._last_request_at: float | None = None
        self._relogin_used = False
        self._blocked_error: str | None = None
        self._device_page: str | None = None

    def fetch_device_page(self) -> str:
        if self._device_page is None:
            self._device_page = self.fetch_page(DEVICE_INFO_PATH)
        return self._device_page

    def _pace(self) -> None:
        now = time.monotonic()
        if self._last_request_at is not None:
            wait = READONLY_REQUEST_PACE_SECONDS - (now - self._last_request_at)
            if wait > 0:
                time.sleep(wait)
        self._last_request_at = now

    def _fetch_once(self, path: str, referer: str) -> str:
        self._pace()
        return fetch_router_page(self.opener, self.base, path, referer=referer)

    def fetch_page(self, path: str, referer: str = "/index.asp") -> str:
        if self._blocked_error is not None:
            raise RouterSessionError(self._blocked_error)
        try:
            return self._fetch_once(path, referer)
        except RouterSessionError as exc:
            if self._relogin_used:
                self._blocked_error = router_session_busy_message(exc)
                raise RouterSessionError(self._blocked_error) from exc
            self._relogin_used = True
            logger.warning(
                "Router session expired or was replaced (%s); re-authenticating once...",
                exc,
            )
            time.sleep(READONLY_SESSION_RETRY_DELAY_SECONDS)
            try:
                login(self.opener, self.cj, self.base, self.username, self.password)
            except Exception as login_exc:
                self._blocked_error = router_session_busy_message(login_exc)
                raise RouterSessionError(self._blocked_error) from login_exc
            try:
                return self._fetch_once(path, referer)
            except RouterSessionError as retry_exc:
                self._blocked_error = router_session_busy_message(retry_exc)
                raise RouterSessionError(self._blocked_error) from retry_exc


def record_fetch_error(errors: list[str], label: str, exc: Exception) -> None:
    if isinstance(exc, RouterSessionError):
        message = str(exc)
        if message not in errors:
            errors.append(message)
    else:
        errors.append(f"{label}: {exc}")


def expected_model_error(model: object) -> str | None:
    found = str(model or "").strip() or "unknown"
    if found == EXPECTED_MODEL:
        return None
    return (
        f"Unsupported router model {found!r}; this helper supports only "
        f"Huawei {EXPECTED_MODEL}."
    )


def verify_router_model(
    opener: urllib.request.OpenerDirector, base: str
) -> dict[str, object]:
    html = fetch_router_page(opener, base, DEVICE_INFO_PATH)
    device, _ = parse_device_status(html)
    error = expected_model_error(device.get("model"))
    if error:
        raise UnsupportedRouterModelError(error)
    return device


def _session_device_page(session: "RouterReadSession") -> str:
    cached = getattr(session, "fetch_device_page", None)
    if callable(cached):
        return cached()
    return session.fetch_page(DEVICE_INFO_PATH)


def verify_session_model(session: "RouterReadSession") -> None:
    html = _session_device_page(session)
    device, _ = parse_device_status(html)
    error = expected_model_error(device.get("model"))
    if error:
        raise UnsupportedRouterModelError(error)


def parse_device_status(html: str) -> tuple[dict[str, object], dict[str, str]]:
    objects = parse_js_objects(html)
    info_rows = objects.get("stDeviceInfo") or []
    row = info_rows[0] if info_rows else {}
    uptime_s = int_or_none(extract_js_var(html, "dev_uptime"))
    device: dict[str, object] = {
        "model": row.get("ModelName", ""),
        "hardware": row.get("HardwareVersion", ""),
        "software": row.get("SoftwareVersion", ""),
        "vendor": row.get("VendorID", ""),
        "release": row.get("ReleaseTime", ""),
        "cpu": extract_js_var(html, "cpuUsed") or "",
        "memory": extract_js_var(html, "memUsed") or "",
        "uptime_s": uptime_s,
        "uptime": format_uptime(uptime_s) if uptime_s is not None else "",
    }
    pon_rows = objects.get("ONTInfo") or []
    pon_row = pon_rows[0] if pon_rows else {}
    pon = {
        "status": pon_row.get("Status", ""),
        "ont_id": pon_row.get("ONTID", ""),
    }
    return device, pon


def parse_wan_dynamic(html: str) -> dict[str, list[dict[str, object]]]:
    objects = parse_js_objects(html)
    pppoe: list[dict[str, object]] = []
    for row in objects.get("WanPPPDynamic", []):
        uptime_s = int_or_none(row.get("Uptime"))
        pppoe.append(
            {
                "domain": row.get("domain", ""),
                "status": row.get("ConnectionStatus", ""),
                "trigger": row.get("ConnectionTrigger", ""),
                "error": row.get("LastConnectionError", ""),
                "ip": row.get("IPAddress", ""),
                "gateway": row.get("Gateway", ""),
                "dns": row.get("dnsstr", ""),
                "uptime_s": uptime_s,
                "uptime": format_uptime(uptime_s) if uptime_s is not None else "",
                "ac": row.get("PPPoEACName", ""),
            }
        )
    ip_rows: list[dict[str, object]] = []
    for row in objects.get("WanIPDynamic", []):
        uptime_s = int_or_none(row.get("Uptime"))
        ip_rows.append(
            {
                "domain": row.get("domain", ""),
                "status": row.get("ConnectionStatus", ""),
                "trigger": row.get("ConnectionTrigger", ""),
                "error": row.get("LastConnectionError", ""),
                "ip": row.get("IPAddress", ""),
                "gateway": row.get("Gateway", ""),
                "dns": row.get("dnsstr", ""),
                "uptime_s": uptime_s,
                "uptime": format_uptime(uptime_s) if uptime_s is not None else "",
            }
        )
    return {"pppoe": pppoe, "ip": ip_rows}


def pppoe_session_info(
    wan: object, current_ip: str | None = None
) -> tuple[int | None, str | None]:
    if not isinstance(wan, dict):
        return None, None
    rows = wan.get("pppoe")
    if not isinstance(rows, list):
        return None, None
    candidates = [
        row
        for row in rows
        if isinstance(row, dict) and isinstance(row.get("uptime_s"), int)
    ]
    if current_ip:
        matched = [row for row in candidates if row.get("ip") == current_ip]
        if not matched:
            return None, None
        candidates = matched
    connected = [row for row in candidates if row.get("status") == "Connected"]
    chosen = connected or candidates
    if not chosen:
        return None, None
    row = chosen[0]
    ip = str(row.get("ip") or "").strip() or None
    return int(row["uptime_s"]), ip


def pppoe_session_uptime(
    wan: object, current_ip: str | None = None
) -> int | None:
    uptime_s, _ = pppoe_session_info(wan, current_ip)
    return uptime_s


def parse_optical_info(html: str) -> dict[str, str]:
    rows = parse_js_objects(html).get("stOpticInfo") or []
    row = rows[0] if rows else {}
    return {
        "link": row.get("LinkStatus", ""),
        "rx_power_dbm": row.get("revOpticPower", ""),
        "tx_power_dbm": row.get("transOpticPower", ""),
        "temperature_c": row.get("temperature", ""),
        "voltage_mv": row.get("voltage", ""),
        "bias_ma": row.get("bias", ""),
        "los": row.get("LosStatus", ""),
        "tx_wavelength_nm": row.get("TxWaveLength", ""),
        "rx_wavelength_nm": row.get("RxWaveLength", ""),
    }


def wifi_band_label(domain: str) -> str:
    instance = domain.rsplit(".", 1)[-1] if domain else ""
    if instance == "1":
        return "2.4 GHz"
    if instance == "5":
        return "5 GHz"
    return f"WLAN {instance}" if instance else "Wi-Fi"


def wifi_security_label(row: dict[str, str]) -> str:
    beacon = row.get("BeaconType", "")
    if beacon == "11i":
        prefix = "WPA2"
        auth = row.get("IEEE11iAuth", "")
        encryption = row.get("IEEE11iEncrypt", "")
    elif beacon == "WPA":
        prefix = "WPA"
        auth = row.get("WPAAuth", "")
        encryption = row.get("WPAEncrypt", "")
    else:
        prefix = beacon or "Unknown"
        auth = row.get("IEEE11iAuth") or row.get("WPAand11iAuth") or ""
        encryption = row.get("IEEE11iEncrypt") or row.get("WPAand11iEncrypt") or ""

    if auth == "PSKAuthentication":
        auth_label = "PSK"
    elif "EAP" in auth or "Enterprise" in auth:
        auth_label = "Enterprise"
    elif not auth or auth.lower() == "none":
        auth_label = "Open"
    else:
        auth_label = auth

    encryption_label = {
        "AESEncryption": "AES",
        "TKIPEncryption": "TKIP",
        "TKIPandAESEncryption": "TKIP+AES",
        "None": "None",
        "": "None",
    }.get(encryption, encryption)

    if auth_label == "Open":
        return "Open"
    label = f"{prefix}-{auth_label}"
    if encryption_label != "None":
        label += f" ({encryption_label})"
    return label


def parse_wifi_info(html: str) -> list[dict[str, object]]:
    radios: list[dict[str, object]] = []
    for row in parse_js_objects(html).get("stWlan", []):
        domain = row.get("domain", "")
        radios.append(
            {
                "domain": domain,
                "band": wifi_band_label(domain),
                "enabled": row.get("enable") == "1",
                "channel": row.get("Channel", ""),
                "standard": row.get("X_HW_Standard", ""),
                "security": wifi_security_label(row),
                "hidden_ssid": row.get("wlHide") == "1",
                "wmm": row.get("wmmEnable") == "1",
                "auto_channel": row.get("AutoChannelEnable") == "1",
                "transmit_power": row.get("TransmitPower", ""),
                "max_clients": row.get("DeviceNum", ""),
            }
        )
    return radios


def parse_connected_devices(html: str) -> list[dict[str, str]]:
    devices: list[dict[str, str]] = []
    seen: set[tuple[str, str]] = set()
    for row in parse_js_objects(html).get("USERDev", []):
        mac = row.get("MacAddr", "")
        ip = row.get("IpAddr", "")
        key = (mac.lower(), ip)
        if key in seen:
            continue
        seen.add(key)
        devices.append(
            {
                "hostname": row.get("HostName", ""),
                "ip": ip,
                "mac": mac,
                "connection": row.get("PortType", ""),
                "interface": row.get("PortID", ""),
                "status": row.get("DevStatus", ""),
                "ip_type": row.get("IpType", ""),
                "device_type": row.get("DevType", ""),
                "connected": row.get("time", ""),
                "rssi_dbm": row.get("RSSI", ""),
                "rate_mbps": row.get("NegotiatedRate", ""),
            }
        )
    return devices


def parse_dhcp_static(html: str) -> list[dict[str, object]]:
    reservations: list[dict[str, object]] = []
    for row in parse_js_objects(html).get("stDhcp", []):
        reservations.append(
            {
                "domain": row.get("domain", ""),
                "enabled": row.get("Enable") == "1",
                "ip": row.get("ipAddress", ""),
                "mac": row.get("macAddress", ""),
            }
        )
    return reservations


def wifi_clients_from_devices(devices: list[dict[str, str]]) -> list[dict[str, str]]:
    return [
        device
        for device in devices
        if device.get("connection", "").upper() == "WIFI"
        and device.get("status", "").lower() == "online"
    ]


def collect_devices_report(session: RouterReadSession) -> dict[str, object]:
    errors: list[str] = []
    devices: list[dict[str, str]] = []
    try:
        html = session.fetch_page(USER_DEVICE_INFO_PATH)
        devices = parse_connected_devices(html)
    except Exception as exc:
        record_fetch_error(errors, "connected devices", exc)
    online = sum(1 for device in devices if device.get("status", "").lower() == "online")
    return {"devices": devices, "online": online, "errors": errors}


def collect_wifi_report(session: RouterReadSession) -> dict[str, object]:
    errors: list[str] = []
    radios: list[dict[str, object]] = []
    devices: list[dict[str, str]] = []
    try:
        html = session.fetch_page(WLAN_INFO_PATH)
        radios = parse_wifi_info(html)
    except Exception as exc:
        record_fetch_error(errors, "Wi-Fi status", exc)
    try:
        html = session.fetch_page(USER_DEVICE_INFO_PATH)
        devices = parse_connected_devices(html)
    except Exception as exc:
        record_fetch_error(errors, "connected devices", exc)
    return {
        "wifi": radios,
        "clients": wifi_clients_from_devices(devices),
        "errors": errors,
    }


def normalize_mac(raw: object) -> str | None:
    """Normalize a MAC address to lowercase colon-separated form, or None."""
    text = str(raw or "").strip().lower()
    if re.fullmatch(r"[0-9a-f]{12}", text):
        text = ":".join(text[i : i + 2] for i in range(0, 12, 2))
    elif re.fullmatch(r"[0-9a-f]{4}\.[0-9a-f]{4}\.[0-9a-f]{4}", text):
        compact = text.replace(".", "")
        text = ":".join(compact[i : i + 2] for i in range(0, 12, 2))
    else:
        text = text.replace("-", ":")
    if not MAC_ADDRESS_RE.fullmatch(text):
        return None
    if text in ("00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff"):
        return None
    return text


def normalize_wlan_ssid(raw: object) -> str | None:
    """Normalize router Wi-Fi SSID names (SSID5, SSID-5, 5) to SSID-N."""
    text = str(raw or "").strip()
    match = WLAN_SSID_RE.fullmatch(text)
    if not match:
        return None
    index = int(match.group(1))
    if not 1 <= index <= 8:
        return None
    return f"SSID-{index}"


def mac_rule_key(mac: object, ssid: object) -> tuple[str, str]:
    """Comparison key for a per-SSID MAC filter rule."""
    norm_mac = normalize_mac(mac) or str(mac or "").strip().lower().replace("-", ":")
    norm_ssid = normalize_wlan_ssid(ssid) or str(ssid or "").strip().upper()
    return norm_mac, norm_ssid


def local_host_interfaces(
    report: dict[str, object] | None = None,
) -> list[dict[str, object]]:
    """Return local network interfaces with MAC and router Wi-Fi association.

    Each record contains at least ``interface``, ``mac``, and ``ssid`` (when the
    router report associates that MAC with a Wi-Fi SSID). Records also track
    whether the interface is wireless and active so whitelist guards can bind
    safety rules to the active Wi-Fi association instead of a bare MAC set.
    """
    report_wifi: dict[str, dict[str, object]] = {}
    if isinstance(report, dict):
        devices = report.get("devices")
        if isinstance(devices, list):
            for device in devices:
                if not isinstance(device, dict):
                    continue
                mac = normalize_mac(device.get("mac"))
                if mac is None:
                    continue
                if str(device.get("connection") or "").strip().upper() != "WIFI":
                    continue
                ssid = normalize_wlan_ssid(device.get("interface"))
                if ssid is None:
                    continue
                online = str(device.get("status") or "").strip().lower() == "online"
                existing = report_wifi.get(mac)
                if existing is None or (online and not existing.get("online")):
                    report_wifi[mac] = {"ssid": ssid, "online": online}

    records: list[dict[str, object]] = []
    try:
        entries = sorted(SYSFS_NET_PATH.iterdir())
    except OSError:
        return records
    for entry in entries:
        try:
            raw = (entry / "address").read_text(encoding="ascii", errors="ignore")
        except OSError:
            continue
        mac = normalize_mac(raw)
        if mac is None:
            continue
        wireless = (entry / "wireless").exists() or (entry / "phy80211").exists()
        try:
            operstate = (entry / "operstate").read_text(encoding="ascii", errors="ignore").strip().lower()
        except OSError:
            operstate = ""
        match = report_wifi.get(mac)
        ssid = str(match["ssid"]) if match is not None else None
        if match is not None:
            wireless = True
        active = False
        if wireless:
            if match is not None and match.get("online"):
                active = True
            elif operstate in ("up", "unknown"):
                active = True
        records.append(
            {
                "interface": entry.name,
                "mac": mac,
                "ssid": ssid,
                "wireless": wireless,
                "active": active,
            }
        )
    return records


def local_host_macs() -> set[str]:
    """Return normalized MAC addresses of this computer's network interfaces."""
    return {
        str(record["mac"])
        for record in local_host_interfaces()
        if record.get("mac")
    }


def _looks_like_wireless_interface(name: str) -> bool:
    return bool(
        re.match(r"^(?:wl|wlan|wifi|wlp|ath|ra\d|SSID)", name, re.IGNORECASE)
    )


def _normalize_protected_records(
    protected: object | None,
) -> tuple[bool, set[str], list[dict[str, object]]]:
    """Normalize bare MAC sets (compat) or structured interface records.

    Returns ``(legacy_mac_set, macs, records)``. A bare set/list of MAC strings
    keeps the historical MAC-only safety behavior; structured records (dicts or
    ``(interface, mac, ssid)`` tuples) are compared with ``mac_rule_key``.
    """
    if protected is None:
        records = local_host_interfaces()
        return (
            False,
            {str(record["mac"]) for record in records if record.get("mac")},
            records,
        )
    if isinstance(protected, str):
        raw_items: list[object] = [protected]
    else:
        try:
            raw_items = list(protected)  # type: ignore[arg-type]
        except TypeError:
            raw_items = [protected]
    if not raw_items or all(isinstance(item, str) for item in raw_items):
        macs = set()
        for item in raw_items:
            mac = normalize_mac(item) or str(item).strip().lower().replace("-", ":")
            if mac:
                macs.add(mac)
        return True, macs, []

    records: list[dict[str, object]] = []
    macs: set[str] = set()
    for item in raw_items:
        interface = ""
        ssid_raw: object = None
        wireless_raw: object = None
        active_raw: object = None
        mac_raw: object = None
        if isinstance(item, dict):
            interface = str(item.get("interface") or item.get("iface") or "")
            mac_raw = item.get("mac")
            ssid_raw = item.get("ssid")
            wireless_raw = item.get("wireless")
            active_raw = item.get("active")
        elif isinstance(item, (tuple, list)):
            if len(item) >= 3:
                interface, mac_raw, ssid_raw = item[0], item[1], item[2]
            elif len(item) == 2:
                mac_raw, ssid_raw = item[0], item[1]
            elif len(item) == 1:
                mac_raw = item[0]
        else:
            interface = str(getattr(item, "interface", "") or "")
            mac_raw = getattr(item, "mac", item)
            ssid_raw = getattr(item, "ssid", None)
            wireless_raw = getattr(item, "wireless", None)
            active_raw = getattr(item, "active", None)
        mac = normalize_mac(mac_raw)
        if mac is None:
            mac = str(mac_raw or "").strip().lower().replace("-", ":")
        if not mac:
            continue
        ssid = normalize_wlan_ssid(ssid_raw)
        if ssid is None:
            ssid = normalize_wlan_ssid(interface)
        if wireless_raw is None:
            wireless = bool(ssid) or _looks_like_wireless_interface(interface)
        else:
            wireless = bool(wireless_raw)
        if active_raw is None:
            active = wireless
        else:
            active = bool(active_raw)
        records.append(
            {
                "interface": interface,
                "mac": mac,
                "ssid": ssid,
                "wireless": wireless,
                "active": active,
            }
        )
        macs.add(mac)
    return False, macs, records


def parse_wlan_mac_filter(html: str) -> dict[str, object]:
    """Parse Wi-Fi MAC filter enabled/policy state and per-SSID rules."""
    enabled_raw = extract_js_var(html, "enableFilter")
    mode_raw = extract_js_var(html, "Mode")
    rules: list[dict[str, str]] = []
    seen: set[str] = set()
    rule_domain_re = re.compile(re.escape(WLAN_MAC_FILTER_RULE_ROOT) + r"\.\d+")
    for constructor, arg_string in JS_CALL_RE.findall(html):
        if constructor != "stMacFilter":
            continue
        values = [value.strip() for value in js_string_values(arg_string)]
        if len(values) < 4:
            continue
        domain, ssid_raw, device_name, mac_raw = values[:4]
        if not rule_domain_re.fullmatch(domain) or domain in seen:
            continue
        seen.add(domain)
        rules.append(
            {
                "domain": domain,
                "ssid": normalize_wlan_ssid(ssid_raw) or ssid_raw.upper(),
                "device_name": device_name,
                "mac": normalize_mac(mac_raw) or mac_raw.lower(),
            }
        )
    return {
        "enabled": str(enabled_raw or "").strip() == "1",
        "policy": "whitelist" if str(mode_raw or "").strip() == "1" else "blacklist",
        "rules": rules,
    }


def management_wifi_devices(report: dict[str, object]) -> list[dict[str, str]]:
    devices = report.get("devices") or []
    return [
        device
        for device in devices
        if isinstance(device, dict)
        and str(device.get("connection", "")).upper() == "WIFI"
    ]


def collect_wlan_mac_filter_report(session: RouterReadSession) -> dict[str, object]:
    errors: list[str] = []
    filter_state: dict[str, object] = {
        "available": False,
        "enabled": False,
        "policy": "blacklist",
        "rules": [],
    }
    devices: list[dict[str, str]] = []
    try:
        html = session.fetch_page(WLAN_MAC_FILTER_PATH)
        parsed = parse_wlan_mac_filter(html)
        filter_state = {"available": True, **parsed}
    except Exception as exc:
        record_fetch_error(errors, "Wi-Fi MAC filter", exc)
    try:
        html = session.fetch_page(USER_DEVICE_INFO_PATH)
        devices = parse_connected_devices(html)
    except Exception as exc:
        record_fetch_error(errors, "connected devices", exc)
    radios: list[dict[str, object]] = []
    try:
        html = session.fetch_page(WLAN_INFO_PATH)
        radios = parse_wifi_info(html)
    except Exception as exc:
        record_fetch_error(errors, "Wi-Fi status", exc)
    return {
        "filter": filter_state,
        "wifi": radios,
        "devices": devices,
        "errors": errors,
    }


def collect_router_status(session: RouterReadSession) -> dict[str, object]:
    errors: list[str] = []

    def load(path: str, label: str, referer: str = "/index.asp") -> str | None:
        try:
            return session.fetch_page(path, referer=referer)
        except Exception as exc:
            record_fetch_error(errors, label, exc)
            return None

    device: dict[str, object] = {}
    pon: dict[str, str] = {}
    try:
        html = _session_device_page(session)
    except Exception as exc:
        record_fetch_error(errors, "device info", exc)
        html = None
    if html is not None:
        device, pon = parse_device_status(html)

    wan: dict[str, list[dict[str, object]]] = {"pppoe": [], "ip": []}
    html = load(WAN_DYNAMIC_INFO, "WAN status", referer=WAN_PAGE)
    if html is not None:
        wan = parse_wan_dynamic(html)

    optical: dict[str, str] = {}
    html = load(OPTIC_INFO_PATH, "optical status")
    if html is not None:
        optical = parse_optical_info(html)

    wifi: list[dict[str, object]] = []
    html = load(WLAN_INFO_PATH, "Wi-Fi status")
    if html is not None:
        wifi = parse_wifi_info(html)

    devices: list[dict[str, str]] = []
    html = load(USER_DEVICE_INFO_PATH, "connected devices")
    if html is not None:
        devices = parse_connected_devices(html)

    dhcp_static: list[dict[str, object]] = []
    html = load(DHCP_STATIC_PATH, "DHCP reservations")
    if html is not None:
        dhcp_static = parse_dhcp_static(html)

    return {
        "device": device,
        "pon": pon,
        "wan": wan,
        "optical": optical,
        "wifi": wifi,
        "devices": devices,
        "dhcp_static": dhcp_static,
        "errors": errors,
    }


def format_voltage(raw: str) -> str:
    text = sanitize_display_text(raw) or "-"
    try:
        millivolts = float(text)
    except (TypeError, ValueError):
        return text
    return f"{millivolts / 1000:.2f} V"


def parse_number(raw: object) -> float | None:
    match = re.search(r"-?\d+(?:\.\d+)?", str(raw or ""))
    if not match:
        return None
    try:
        return float(match.group(0))
    except ValueError:
        return None


def health_color(text: str, level: str) -> str:
    safe_text = sanitize_display_text(text)
    code = {"good": "32", "warn": "33", "bad": "31"}.get(level)
    return color(safe_text, code) if code else safe_text


def format_percent_health(raw: object) -> str:
    text = sanitize_display_text(raw) or "-"
    value = parse_number(text)
    if value is None:
        return text
    if value >= 85:
        level = "bad"
    elif value >= 70:
        level = "warn"
    else:
        level = "good"
    return health_color(text, level)


def format_temperature_health(raw: object) -> str:
    text = sanitize_display_text(raw)
    value = parse_number(text)
    if value is None:
        return "-" if not text else text
    if value >= 65:
        level = "bad"
    elif value >= 50:
        level = "warn"
    else:
        level = "good"
    return health_color(f"{text} C", level)


def format_optical_rx(raw: object) -> str:
    text = sanitize_display_text(raw) or "-"
    value = parse_number(text)
    if value is None:
        return f"{text} dBm"
    if value < -27:
        label, level = "Weak", "bad"
    elif value < -25:
        label, level = "Fair", "warn"
    elif value > -8:
        label, level = "High", "warn"
    else:
        label, level = "Good", "good"
    return f"{text} dBm ({health_color(label, level)})"


def signal_quality(raw: object) -> tuple[str, str] | None:
    value = parse_number(raw)
    if value is None or value == 0:
        return None
    if value >= -50:
        return "Excellent", "good"
    if value >= -60:
        return "Good", "good"
    if value >= -70:
        return "Fair", "warn"
    return "Weak", "bad"


def security_level(security: str) -> str:
    text = security.upper()
    if "WPA3" in text:
        return "good"
    if "WPA2" in text and "AES" in text and "TKIP" not in text:
        return "good"
    if "WPA" in text:
        return "warn"
    return "bad"


def ellipsize(text: str, width: int) -> str:
    safe_text = sanitize_display_text(text)
    if width <= 0:
        return ""
    if len(safe_text) <= width:
        return safe_text
    if width == 1:
        return "…"
    return safe_text[: width - 1] + "…"


def short_wan_domain(domain: object, fallback: str = "WAN") -> str:
    text = sanitize_display_text(domain)
    match = re.search(
        r"(WANConnectionDevice\.\d+\.(?:WANPPPConnection|WANIPConnection)\.\d+)",
        text,
    )
    if match:
        return match.group(1)
    return text or sanitize_display_text(fallback) or "WAN"


def format_wifi_lines(
    radios: list[dict[str, object]],
    *,
    detailed: bool = False,
    clients: list[dict[str, str]] | None = None,
) -> list[str]:
    if not radios:
        return ["    No Wi-Fi entries found."]
    lines: list[str] = []
    for radio in radios:
        if not isinstance(radio, dict):
            continue
        state = "on" if radio.get("enabled") else "off"
        state_text = color(state, "1;32" if radio.get("enabled") else "1;33")
        band = sanitize_display_text(radio.get("band")) or "Wi-Fi"
        channel = sanitize_display_text(radio.get("channel")) or "-"
        channel_text = f"{channel} (auto)" if radio.get("auto_channel") else channel
        standard = sanitize_display_text(radio.get("standard")) or "-"
        security = sanitize_display_text(radio.get("security")) or "-"
        security_text = health_color(security, security_level(security))
        flags: list[str] = []
        if radio.get("hidden_ssid"):
            flags.append("hidden SSID")
        if radio.get("wmm"):
            flags.append("WMM")
        if detailed:
            lines.append(f"    {band} [{state_text}]")
            lines.append(f"      Channel  : {channel_text}")
            lines.append(f"      Standard : {standard}")
            lines.append(f"      Security : {security_text}")
            lines.append(f"      Features : {', '.join(flags) if flags else 'none'}")
            limits: list[str] = []
            max_clients = sanitize_display_text(radio.get("max_clients"))
            if max_clients:
                limits.append(f"max clients {max_clients}")
            transmit_power = sanitize_display_text(radio.get("transmit_power"))
            if transmit_power:
                limits.append(f"TX power {transmit_power}")
            if limits:
                lines.append("      Limits   : " + " | ".join(limits))
            if clients is not None:
                radio_domain = sanitize_display_text(radio.get("domain"))
                instance = radio_domain.rsplit(".", 1)[-1]
                if instance.isdigit():
                    count = sum(
                        1
                        for client in clients
                        if sanitize_display_text(client.get("interface"))
                        == f"SSID{instance}"
                    )
                    lines.append(f"      Clients  : {count}")
        else:
            parts = [band, state_text, f"ch {channel_text}", standard, security_text]
            if flags:
                parts.append(", ".join(flags))
            lines.append("    " + " | ".join(parts))
    return lines


def format_device_lines(devices: list[dict[str, str]]) -> list[str]:
    if not devices:
        return ["    No connected devices found."]
    ordered = sorted(
        devices,
        key=lambda item: (
            sanitize_display_text(item.get("status")).lower() != "online",
            sanitize_display_text(item.get("ip")),
        ),
    )
    headers = ("IP", "Hostname", "Connection", "Port", "Status", "MAC", "Details")
    caps = (39, 24, 10, 10, 8, 17)
    plain_rows: list[tuple[str, ...]] = []
    rich_rows: list[tuple[str, ...]] = []
    for device in ordered:
        if not isinstance(device, dict):
            continue
        details_plain: list[str] = []
        details_rich: list[str] = []
        rssi_raw = sanitize_display_text(device.get("rssi_dbm"))
        quality = signal_quality(rssi_raw)
        if quality:
            label, level = quality
            details_plain.append(f"{rssi_raw} dBm ({label})")
            details_rich.append(f"{rssi_raw} dBm ({health_color(label, level)})")
        rate = sanitize_display_text(device.get("rate_mbps"))
        if rate and rate != "0":
            details_plain.append(f"{rate} Mbps")
            details_rich.append(f"{rate} Mbps")
        connected = sanitize_display_text(device.get("connected"))
        if connected:
            details_plain.append(f"connected {connected}")
            details_rich.append(f"connected {connected}")
        fields = (
            sanitize_display_text(device.get("ip")) or "-",
            sanitize_display_text(device.get("hostname")) or "-",
            sanitize_display_text(device.get("connection")) or "-",
            sanitize_display_text(device.get("interface")) or "-",
            sanitize_display_text(device.get("status")) or "-",
            sanitize_display_text(device.get("mac")) or "-",
        )
        plain_rows.append((*fields, " | ".join(details_plain)))
        rich_rows.append((*fields, " | ".join(details_rich)))

    widths = []
    for index, cap in enumerate(caps):
        max_width = max(
            len(headers[index]),
            *(len(row[index]) for row in plain_rows),
        )
        widths.append(min(max_width, cap))

    lines = [
        "    "
        + " ".join(f"{headers[index]:<{widths[index]}}" for index in range(6))
        + " Details"
    ]
    for plain, rich in zip(plain_rows, rich_rows):
        status_plain = ellipsize(plain[4], widths[4])
        status_lower = plain[4].lower()
        status_code = "32" if status_lower == "online" else "31" if status_lower == "offline" else "33"
        cells = [
            f"{ellipsize(plain[0], widths[0]):<{widths[0]}}",
            f"{ellipsize(plain[1], widths[1]):<{widths[1]}}",
            f"{ellipsize(plain[2], widths[2]):<{widths[2]}}",
            f"{ellipsize(plain[3], widths[3]):<{widths[3]}}",
            color(f"{status_plain:<{widths[4]}}", status_code),
            f"{ellipsize(plain[5], widths[5]):<{widths[5]}}",
            rich[6],
        ]
        lines.append("    " + " ".join(cells).rstrip())
    return lines


def format_status_dashboard(data: dict[str, object]) -> str:
    lines = [""]
    lines.append(color("================================", "36"))
    lines.append(color("  Router Status", "1;36"))
    lines.append(color("--------------------------------", "36"))

    device = data.get("device") or {}
    if isinstance(device, dict) and any(
        device.get(key) for key in ("model", "hardware", "software", "uptime")
    ):
        lines.append("  Device")
        model = sanitize_display_text(device.get("model")) or "unknown"
        if model != EXPECTED_MODEL:
            model = f"{model} (unsupported)"
        lines.append(f"    Model    : {model}")
        hardware = sanitize_display_text(device.get("hardware"))
        if hardware:
            lines.append(f"    Hardware : {hardware}")
        software = sanitize_display_text(device.get("software"))
        if software:
            lines.append(f"    Software : {software}")
        uptime = sanitize_display_text(device.get("uptime"))
        if uptime:
            lines.append(f"    Uptime   : {uptime}")
            uptime_s = device.get("uptime_s")
            if isinstance(uptime_s, int):
                lines.append(f"    Last boot: {format_boot_time(uptime_s)}")
        if device.get("cpu") or device.get("memory"):
            lines.append(
                f"    CPU/Mem  : {format_percent_health(device.get('cpu'))} / "
                f"{format_percent_health(device.get('memory'))}"
            )

    pon = data.get("pon") or {}
    if isinstance(pon, dict) and pon.get("status"):
        state = sanitize_display_text(pon.get("status"))
        if state:
            label = PON_STATE_LABELS.get(state)
            state_text = f"{state} ({label})" if label else state
            level = "good" if state == "O5" else "bad" if state in ("O6", "O7") else "warn"
            ont_id_value = sanitize_display_text(pon.get("ont_id"))
            ont_id = f" | ONT {ont_id_value}" if ont_id_value else ""
            lines.append("  PON")
            lines.append(f"    Status   : {health_color(state_text, level)}{ont_id}")

    wan = data.get("wan") or {}
    if isinstance(wan, dict):
        pppoe = wan.get("pppoe") or []
        if pppoe:
            lines.append("  WAN (PPPoE)")
            for row in pppoe:
                row_dict = row if isinstance(row, dict) else {}
                status = sanitize_display_text(row_dict.get("status")) or "unknown"
                status_text = health_color(status, "good" if status == "Connected" else "warn")
                lines.append(
                    f"    Connection : {short_wan_domain(row_dict.get('domain'), 'WANPPPConnection')}"
                )
                ip = sanitize_display_text(row_dict.get("ip")) or "-"
                gateway = sanitize_display_text(row_dict.get("gateway")) or "-"
                lines.append(
                    f"    Status     : {status_text} | IP: {ip} "
                    f"| Gateway: {gateway}"
                )
                dns = sanitize_display_text(row_dict.get("dns")) or "-"
                lines.append(f"    DNS        : {dns}")
                details = []
                uptime = sanitize_display_text(row_dict.get("uptime"))
                if uptime:
                    details.append(f"Uptime: {uptime}")
                ac = sanitize_display_text(row_dict.get("ac"))
                if ac:
                    details.append(f"AC: {ac}")
                trigger = sanitize_display_text(row_dict.get("trigger"))
                if trigger:
                    details.append(f"Trigger: {trigger}")
                if details:
                    lines.append("    Session    : " + " | ".join(details))
                error = sanitize_display_text(row_dict.get("error"))
                if error and error != "ERROR_NONE":
                    lines.append(color(f"    Error      : {error}", "33"))
        else:
            lines.append("  WAN")
            lines.append("    No PPPoE WAN entries found.")
        other_ip: list[tuple[dict[str, object], str]] = []
        for row in (wan.get("ip") or []):
            if not isinstance(row, dict):
                continue
            ip = sanitize_display_text(row.get("ip"))
            if ip and ip != "0.0.0.0":
                other_ip.append((row, ip))
        if other_ip:
            lines.append("  Other WAN")
            for row, ip in other_ip:
                status = sanitize_display_text(row.get("status")) or "unknown"
                status_text = health_color(status, "good" if status == "Connected" else "warn")
                lines.append(
                    f"    {short_wan_domain(row.get('domain'), 'WANIPConnection')}: "
                    f"{status_text} ({ip})"
                )

    optical = data.get("optical") or {}
    if isinstance(optical, dict) and any(
        optical.get(key) for key in ("link", "rx_power_dbm", "tx_power_dbm")
    ):
        link = sanitize_display_text(optical.get("link")) or "-"
        link_text = health_color(link, "good" if link.lower() == "ok" else "warn")
        tx_power = sanitize_display_text(optical.get("tx_power_dbm")) or "-"
        los = sanitize_display_text(optical.get("los")) or "-"
        bias = sanitize_display_text(optical.get("bias_ma")) or "-"
        lines.append("  Fiber / Optical")
        lines.append(
            f"    Link     : {link_text} | Rx: {format_optical_rx(optical.get('rx_power_dbm'))} | "
            f"Tx: {tx_power} dBm | LOS: {los}"
        )
        lines.append(
            f"    Temp     : {format_temperature_health(optical.get('temperature_c'))} | "
            f"Voltage: {format_voltage(str(optical.get('voltage_mv') or ''))} | "
            f"Bias: {bias} mA"
        )

    lines.append("  Wi-Fi")
    lines.extend(format_wifi_lines(data.get("wifi") or []))  # type: ignore[arg-type]

    devices = data.get("devices") or []
    online_count = sum(
        1
        for device in devices
        if isinstance(device, dict)
        and sanitize_display_text(device.get("status")).lower() == "online"
    )
    total_devices = len(devices)
    device_summary = (
        f"{online_count} online"
        if online_count == total_devices
        else f"{online_count} online / {total_devices} total"
    )
    lines.append(f"  Connected devices: {device_summary}")
    lines.extend(format_device_lines(devices))  # type: ignore[arg-type]

    dhcp_static = data.get("dhcp_static") or []
    if dhcp_static:
        lines.append(f"  DHCP reservations ({len(dhcp_static)})")
        for row in dhcp_static:
            if not isinstance(row, dict):
                continue
            state = "enabled" if row.get("enabled") else "disabled"
            ip = sanitize_display_text(row.get("ip")) or "-"
            mac = sanitize_display_text(row.get("mac")) or "-"
            lines.append(f"    {ip} -> {mac} ({state})")

    for error in data.get("errors") or []:
        safe_error = sanitize_display_text(error)
        lines.append(color(f"  Warning: {safe_error}", "33"))
    lines.append(color("================================", "36"))
    return "\n".join(lines)


def format_devices_report(report: dict[str, object]) -> str:
    devices = report.get("devices") or []
    lines = [""]
    lines.append(color("================================", "36"))
    lines.append(color("  Connected Devices", "1;36"))
    lines.append(color("--------------------------------", "36"))
    online = int(report.get("online", 0) or 0)
    total = len(devices)
    summary = f"{online} online" if online == total else f"{online} online / {total} total"
    lines.append(f"  Devices  : {summary}")
    lines.extend(format_device_lines(devices))  # type: ignore[arg-type]
    for error in report.get("errors") or []:
        safe_error = sanitize_display_text(error)
        lines.append(color(f"  Warning: {safe_error}", "33"))
    lines.append(color("================================", "36"))
    return "\n".join(lines)


def format_wifi_report(report: dict[str, object]) -> str:
    lines = [""]
    lines.append(color("================================", "36"))
    lines.append(color("  Wi-Fi Status", "1;36"))
    lines.append(color("--------------------------------", "36"))
    clients = report.get("clients") or []
    lines.extend(
        format_wifi_lines(
            report.get("wifi") or [],  # type: ignore[arg-type]
            detailed=True,
            clients=clients,  # type: ignore[arg-type]
        )
    )
    lines.append(color("--------------------------------", "36"))
    lines.append(f"  Connected Wi-Fi clients: {len(clients)}")
    lines.extend(format_device_lines(clients))  # type: ignore[arg-type]
    for error in report.get("errors") or []:
        safe_error = sanitize_display_text(error)
        lines.append(color(f"  Warning: {safe_error}", "33"))
    lines.append(color("================================", "36"))
    return "\n".join(lines)


def _mac_filter_policy_text(policy: object) -> str:
    if str(policy) == "whitelist":
        return "Whitelist (only listed devices allowed)"
    return "Blacklist (listed devices blocked)"


def _device_matches_rule(device: dict[str, str], rule: dict[str, str]) -> bool:
    return mac_rule_key(device.get("mac"), device.get("interface")) == mac_rule_key(
        rule.get("mac"), rule.get("ssid")
    )


def format_mac_filter_report(report: dict[str, object]) -> str:
    filter_state = report.get("filter")
    if not isinstance(filter_state, dict):
        filter_state = {}
    available = bool(filter_state.get("available", True))
    enabled = bool(filter_state.get("enabled"))
    policy = filter_state.get("policy") or "blacklist"
    rules = filter_state.get("rules")
    if not isinstance(rules, list):
        rules = []
    lines = [""]
    lines.append(color("================================", "36"))
    lines.append(color("  Wi-Fi Access Control", "1;36"))
    lines.append(color("--------------------------------", "36"))
    if available:
        status = "Enabled" if enabled else "Disabled"
        status_color = "1;32" if enabled else "2"
        lines.append(f"  Filter : {color(status, status_color)}")
        lines.append(f"  Policy : {_mac_filter_policy_text(policy)}")
        lines.append(f"  Rules  : {len(rules)} / {WLAN_MAC_FILTER_MAX_RULES}")
    else:
        lines.append(color("  Filter : state unavailable", "33"))

    if rules:
        lines.append(color("  MAC filter rules:", "36"))
        for index, rule in enumerate(rules, 1):
            if not isinstance(rule, dict):
                continue
            name = sanitize_display_text(rule.get("device_name")) or "-"
            rule_ssid = sanitize_display_text(rule.get("ssid")) or "?"
            rule_mac = sanitize_display_text(rule.get("mac")) or "?"
            lines.append(
                f"    {index}) {rule_ssid:<7} "
                f"{rule_mac:<17} {name}"
            )
    elif available:
        lines.append(color("  MAC filter rules: none", "2"))

    if "wifi" in report:
        lines.append(color("  Wi-Fi radios:", "36"))
        lines.extend(format_wifi_lines(report.get("wifi") or []))  # type: ignore[arg-type]

    wifi_devices = management_wifi_devices(report)
    if wifi_devices:
        lines.append(color("  Wi-Fi devices:", "36"))
        for index, device in enumerate(wifi_devices, 1):
            listed = any(_device_matches_rule(device, rule) for rule in rules if isinstance(rule, dict))
            tag = "listed" if listed else "not listed"
            hostname = ellipsize(
                sanitize_display_text(device.get("hostname")) or "--", 22
            )
            status = sanitize_display_text(device.get("status")) or "--"
            status_text = "Online" if status.lower() == "online" else status
            raw_interface = device.get("interface")
            iface = normalize_wlan_ssid(raw_interface) or (
                sanitize_display_text(raw_interface) or "?"
            )
            device_mac = sanitize_display_text(device.get("mac")) or "?"
            lines.append(
                f"    {index}) {hostname:<22} {device_mac:<17} "
                f"{iface:<8} {status_text:<7} [{tag}]"
            )
    else:
        lines.append(color("  Wi-Fi devices: none", "2"))

    for error in report.get("errors") or []:
        safe_error = sanitize_display_text(error)
        lines.append(color(f"  Warning: {safe_error}", "33"))
    lines.append(color("================================", "36"))
    return "\n".join(lines)


def format_management_screen(
    report: dict[str, object], message: str | None = None
) -> list[str]:
    lines = format_mac_filter_report(report).splitlines()
    filter_state = report.get("filter")
    if not isinstance(filter_state, dict):
        filter_state = {}
    available = bool(filter_state.get("available", True))
    policy = str(filter_state.get("policy") or "blacklist")
    lines.append(color("  Management actions:", "1;36"))
    lines.append("    1 Refresh")
    if not available:
        lines.append("    0 Back to home")
    else:
        if policy == "whitelist":
            lines.append("    2 Add allow rule for Wi-Fi device")
            lines.append("    3 Remove rule (deny device)")
        else:
            lines.append("    2 Add block rule for Wi-Fi device")
            lines.append("    3 Remove rule (unblock device)")
        lines.append("    4 Enable / disable filter")
        target_policy = "blacklist" if policy == "whitelist" else "whitelist"
        lines.append(f"    5 Switch policy to {target_policy}")
        lines.append("    6 Add rule by MAC")
        lines.append("    0 Back to home")
    if message:
        lines.append(color(f"  {sanitize_display_text(message)}", "31"))
    return lines


def _show_readonly(
    base: str,
    username: str,
    password: str,
    *,
    collector,
    formatter,
    as_json: bool,
    label: str,
) -> dict[str, object]:
    opener, cj = build_opener()
    try:
        logger.info("Checking router %s...", label)
        login(opener, cj, base, username, password)
        session = RouterReadSession(opener, cj, base, username, password)
        try:
            verify_session_model(session)
            payload = collector(session)
        finally:
            logout(opener, base)
    finally:
        close_router_connections(opener)
    if as_json:
        print(
            json.dumps(
                sanitize_display_payload(payload), indent=2, ensure_ascii=False
            )
        )
    else:
        print(formatter(payload))
    return payload


def show_router_status(
    base: str,
    username: str,
    password: str,
    as_json: bool = False,
) -> dict[str, object]:
    return _show_readonly(
        base,
        username,
        password,
        collector=collect_router_status,
        formatter=format_status_dashboard,
        as_json=as_json,
        label="status",
    )


def show_connected_devices(
    base: str,
    username: str,
    password: str,
    as_json: bool = False,
) -> dict[str, object]:
    return _show_readonly(
        base,
        username,
        password,
        collector=collect_devices_report,
        formatter=format_devices_report,
        as_json=as_json,
        label="devices",
    )


def show_wifi_status(
    base: str,
    username: str,
    password: str,
    as_json: bool = False,
) -> dict[str, object]:
    return _show_readonly(
        base,
        username,
        password,
        collector=collect_wifi_report,
        formatter=format_wifi_report,
        as_json=as_json,
        label="Wi-Fi status",
    )


def fetch_wlan_mac_filter_report(
    base: str,
    username: str,
    password: str,
) -> dict[str, object]:
    opener, cj = build_opener()
    try:
        logger.info("Checking router Wi-Fi access control...")
        login(opener, cj, base, username, password)
        session = RouterReadSession(opener, cj, base, username, password)
        try:
            verify_session_model(session)
            return collect_wlan_mac_filter_report(session)
        finally:
            logout(opener, base)
    finally:
        close_router_connections(opener)


def show_mac_filter_status(
    base: str,
    username: str,
    password: str,
    as_json: bool = False,
) -> dict[str, object]:
    return _show_readonly(
        base,
        username,
        password,
        collector=collect_wlan_mac_filter_report,
        formatter=format_mac_filter_report,
        as_json=as_json,
        label="Wi-Fi access control",
    )


def sanitize_rule_name(raw: object, fallback: str) -> str:
    text = " ".join(str(raw or "").split())
    text = "".join(char for char in text if char.isprintable())
    return text[:32] if text else fallback


def _wlan_mac_filter_cgi_url(base: str, cgi: str, x_value: str) -> str:
    return (
        f"{base}/html/bbsp/wlanmacfilter/{cgi}.cgi"
        f"?x={x_value}&RequestFile={WLAN_MAC_FILTER_REQUEST_FILE}"
    )


def _post_wlan_mac_filter_form(
    opener: urllib.request.OpenerDirector,
    base: str,
    cgi: str,
    x_value: str,
    payload: dict[str, str],
    *,
    label: str,
) -> None:
    url = _wlan_mac_filter_cgi_url(base, cgi, x_value)
    data = urllib.parse.urlencode(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, method="POST")
    req.add_header("Referer", f"{base}{WLAN_MAC_FILTER_PATH}")
    try:
        with opener.open(req, timeout=15) as resp:
            body = resp.read(500_000).decode("utf-8", errors="ignore")
            status = int(getattr(resp, "status", 200))
            if status >= 400:
                raise RuntimeError(f"{label} returned HTTP {status}")
    except urllib.error.HTTPError as exc:
        raise RuntimeError(f"{label} rejected: HTTP {exc.code} {exc.reason}") from exc
    except (ConnectionResetError, TimeoutError, urllib.error.URLError) as exc:
        raise RuntimeError(f"{label} failed: {exc}") from exc
    if looks_like_login_page(body):
        raise RuntimeError(f"{label} failed: router returned the login page")


def add_wlan_mac_rule(
    opener: urllib.request.OpenerDirector,
    base: str,
    mac: str,
    ssid: str,
    device_name: str = "",
) -> None:
    norm_mac = normalize_mac(mac)
    if norm_mac is None:
        raise ValueError(f"Invalid MAC address: {mac!r}")
    norm_ssid = normalize_wlan_ssid(ssid)
    if norm_ssid is None:
        raise ValueError(f"Invalid Wi-Fi SSID: {ssid!r}")
    name = sanitize_rule_name(device_name, norm_mac)
    display_name = sanitize_display_text(device_name) or norm_mac
    token = fetch_csrf_token(opener, base, WLAN_MAC_FILTER_PATH)
    _post_wlan_mac_filter_form(
        opener,
        base,
        "add",
        WLAN_MAC_FILTER_RULE_ROOT,
        {
            "x.SourceMACAddress": norm_mac,
            "x.SSIDName": norm_ssid,
            "x.DeviceName": name,
            "x.Enable": "1",
            "x.X_HW_Token": token,
        },
        label="Wi-Fi MAC filter add",
    )
    logger.info(
        "Added Wi-Fi MAC filter rule %s on %s (%s).",
        norm_mac,
        norm_ssid,
        display_name,
    )


def delete_wlan_mac_rule(
    opener: urllib.request.OpenerDirector,
    base: str,
    rule_domain: str,
) -> None:
    domain = str(rule_domain or "").strip()
    if not re.fullmatch(re.escape(WLAN_MAC_FILTER_RULE_ROOT) + r"\.\d+", domain):
        raise ValueError(f"Invalid Wi-Fi MAC filter rule domain: {domain!r}")
    token = fetch_csrf_token(opener, base, WLAN_MAC_FILTER_PATH)
    _post_wlan_mac_filter_form(
        opener,
        base,
        "del",
        WLAN_MAC_FILTER_RULE_ROOT,
        {domain: "", "x.X_HW_Token": token},
        label="Wi-Fi MAC filter delete",
    )
    logger.info("Removed Wi-Fi MAC filter rule %s.", domain)


def set_wlan_mac_filter_state(
    opener: urllib.request.OpenerDirector,
    base: str,
    *,
    enabled: bool,
    policy: str,
) -> None:
    if policy not in ("blacklist", "whitelist"):
        raise ValueError(f"Invalid Wi-Fi MAC filter policy: {policy!r}")
    token = fetch_csrf_token(opener, base, WLAN_MAC_FILTER_PATH)
    _post_wlan_mac_filter_form(
        opener,
        base,
        "set",
        WLAN_MAC_FILTER_ROOT,
        {
            "x.WlanMacFilterRight": "1" if enabled else "0",
            "x.WlanMacFilterPolicy": "1" if policy == "whitelist" else "0",
            "x.X_HW_Token": token,
        },
        label="Wi-Fi MAC filter update",
    )
    logger.info(
        "Updated Wi-Fi MAC filter: %s, policy=%s.",
        "enabled" if enabled else "disabled",
        policy,
    )


def apply_router_change(
    base: str,
    username: str,
    password: str,
    label: str,
    callback,
) -> None:
    """Login, verify the router model, run one write callback, then log out."""
    opener, cj = build_opener()
    try:
        logger.info("Updating router %s...", label)
        login(opener, cj, base, username, password)
        try:
            verify_router_model(opener, base)
            callback(opener)
        finally:
            logout(opener, base)
    finally:
        close_router_connections(opener)


def _filter_rules(filter_state: dict[str, object]) -> list[dict[str, str]]:
    rules = filter_state.get("rules")
    if not isinstance(rules, list):
        return []
    return [rule for rule in rules if isinstance(rule, dict)]


def wlan_rule_exists(
    filter_state: dict[str, object], mac: object, ssid: object
) -> bool:
    key = mac_rule_key(mac, ssid)
    return any(
        mac_rule_key(rule.get("mac"), rule.get("ssid")) == key
        for rule in _filter_rules(filter_state)
    )


def mac_filter_whitelist_problem(
    filter_state: dict[str, object],
    protected_macs: object | None = None,
) -> str | None:
    """Return why whitelist mode would be unsafe, or None when it is safe."""
    rules = _filter_rules(filter_state)
    if not rules:
        return (
            "Refusing whitelist mode with no allow rules: every Wi-Fi device "
            "would be blocked. Add an allow rule first."
        )
    legacy, protected, records = _normalize_protected_records(protected_macs)
    if legacy:
        if not protected:
            return (
                "Cannot determine this computer's MAC address; refusing whitelist "
                "mode without a safety allow rule."
            )
        if not any(normalize_mac(rule.get("mac")) in protected for rule in rules):
            listed = ", ".join(sorted(protected))
            return (
                "Refusing whitelist mode without an allow rule for this computer's "
                f"MAC ({listed}). Add an allow rule for it first."
            )
        return None

    active_records: list[dict[str, object]] = []
    unknown_records: list[dict[str, object]] = []
    for record in records:
        if record.get("wireless") is False or record.get("active") is False:
            continue
        if not record.get("ssid"):
            unknown_records.append(record)
            continue
        active_records.append(record)
    if unknown_records or not active_records:
        return (
            "Cannot determine this computer's active Wi-Fi interface/SSID; "
            "refusing whitelist mode without a matching allow rule."
        )
    missing: list[dict[str, object]] = []
    rule_keys = {
        mac_rule_key(rule.get("mac"), rule.get("ssid")) for rule in rules
    }
    for record in active_records:
        key = mac_rule_key(record.get("mac"), record.get("ssid"))
        if key not in rule_keys:
            missing.append(record)
    if missing:
        listed = ", ".join(
            f"{record.get('mac')} on {record.get('ssid')}" for record in missing
        )
        return (
            "Refusing whitelist mode without an allow rule for this computer's "
            f"Wi-Fi interface/SSID ({listed}). Add an allow rule for it first."
        )
    return None


def mac_filter_add_problem(
    filter_state: dict[str, object],
    mac: object,
    protected_macs: object | None = None,
) -> str | None:
    norm_mac = normalize_mac(mac)
    if norm_mac is None:
        return f"Invalid MAC address: {mac!r}"
    policy = str(filter_state.get("policy") or "blacklist")
    _, protected, _ = _normalize_protected_records(protected_macs)
    if policy != "whitelist" and norm_mac in protected:
        return (
            f"Refusing to block this computer's MAC ({norm_mac}). "
            "Blocking it would lock you out of the router."
        )
    return None


def mac_filter_remove_problem(
    filter_state: dict[str, object],
    rule: dict[str, str],
    protected_macs: object | None = None,
) -> str | None:
    policy = str(filter_state.get("policy") or "blacklist")
    if policy != "whitelist":
        return None
    legacy, protected, records = _normalize_protected_records(protected_macs)
    rule_key = mac_rule_key(rule.get("mac"), rule.get("ssid"))
    if legacy:
        rule_mac = normalize_mac(rule.get("mac"))
        if rule_mac in protected:
            return (
                f"Refusing to remove the whitelist rule for this computer's MAC "
                f"({rule_mac}); it would lock you out."
            )
    else:
        for record in records:
            if record.get("mac") != rule_key[0]:
                continue
            if record.get("wireless") is False or record.get("active") is False:
                continue
            if not record.get("ssid"):
                return (
                    "Cannot determine this computer's active Wi-Fi interface/SSID "
                    f"for MAC {rule_key[0]}; refusing to remove the whitelist rule."
                )
            record_key = mac_rule_key(record.get("mac"), record.get("ssid"))
            if record_key == rule_key:
                return (
                    "Refusing to remove the whitelist rule for this computer's "
                    f"Wi-Fi interface/SSID ({record_key[0]} on {record_key[1]}); "
                    "it would lock you out."
                )
    if bool(filter_state.get("enabled")) and len(_filter_rules(filter_state)) <= 1:
        return "Refusing to remove the last whitelist rule while the filter is enabled."
    return None


def read_line(prompt: str) -> str:
    """Read one stripped line of input; raises EOFError on closed stdin."""
    sys.stdout.write(prompt)
    sys.stdout.flush()
    line = sys.stdin.readline()
    if line == "":
        raise EOFError
    return line.strip()


def run_management_menu(
    base: str,
    username: str,
    password: str,
    *,
    report_fetcher=None,
    protected_macs: object | None = None,
) -> None:
    """Interactive Wi-Fi access control (list/add/remove/enable/policy)."""
    fetcher = report_fetcher or fetch_wlan_mac_filter_report
    report: dict[str, object] | None = None
    message: str | None = None

    def current_protected(current: dict[str, object] | None) -> object:
        if protected_macs is not None:
            return protected_macs
        return local_host_interfaces(current)

    def refresh(current: dict[str, object] | None) -> dict[str, object] | None:
        try:
            return fetcher(base, username, password)
        except Exception as exc:
            logger.error("Could not refresh Wi-Fi access control: %s", exc)
            nonlocal message
            message = f"FAILED to refresh: {sanitize_display_text(exc)}"
            return current

    def pick_index(count: int, label: str) -> int | None:
        try:
            raw = read_line(f"  Select {label} [1-{count}, 0 to cancel] › ")
        except EOFError:
            return None
        if raw in ("0", ""):
            return None
        try:
            index = int(raw)
        except ValueError:
            return None
        if not 1 <= index <= count:
            return None
        return index - 1

    while True:
        if report is None:
            clear_screen()
            print("  Fetching Wi-Fi access control...", flush=True)
            try:
                report = fetcher(base, username, password)
            except Exception as exc:
                logger.error("Could not load Wi-Fi access control: %s", exc)
                print(color(f"  FAILED: {sanitize_display_text(exc)}", "31"))
                return
            message = None

        clear_screen()
        print("\n".join(format_management_screen(report, message)))
        message = None
        state = report.get("filter")
        if not isinstance(state, dict):
            state = {}
        available = bool(state.get("available", True))
        try:
            choice = read_key(color("  Manage › ", "1;36"), skip_whitespace=True)
        except (EOFError, KeyboardInterrupt):
            print()
            return
        if choice == "0":
            return
        if choice == "1":
            report = None
            continue
        if not available:
            message = "Invalid choice. Wi-Fi access control state is unavailable."
            continue

        policy = str(state.get("policy") or "blacklist")
        enabled = bool(state.get("enabled"))
        rules = _filter_rules(state)

        if choice == "2":
            devices = management_wifi_devices(report)
            if not devices:
                message = "No Wi-Fi devices found."
                continue
            print()
            for idx, device in enumerate(devices, 1):
                print(
                    f"    {idx}) "
                    f"{sanitize_display_text(device.get('hostname')) or '--'}  "
                    f"{sanitize_display_text(device.get('mac'))}  "
                    f"{sanitize_display_text(device.get('interface'))}  "
                    f"{sanitize_display_text(device.get('status'))}"
                )
            index = pick_index(len(devices), "device")
            if index is None:
                message = "Cancelled."
                continue
            device = devices[index]
            mac = normalize_mac(device.get("mac"))
            ssid = normalize_wlan_ssid(device.get("interface"))
            if mac is None or ssid is None:
                message = "Device has an invalid MAC or SSID interface."
                continue
            if wlan_rule_exists(state, mac, ssid):
                message = f"Rule already exists for {mac} on {ssid}."
                continue
            problem = mac_filter_add_problem(state, mac, current_protected(report))
            if problem:
                message = problem
                continue
            verb = "allow" if policy == "whitelist" else "block"
            raw_name = device.get("hostname")
            name = sanitize_rule_name(raw_name, mac)
            display_name = sanitize_display_text(raw_name) or mac
            confirm = (
                f"Add {verb} rule for {display_name} ({mac}) on {ssid}? "
                "[y/N]: "
            )
            try:
                answer = read_key(f"  {confirm}")
            except (EOFError, KeyboardInterrupt):
                answer = ""
            if answer not in ("y", "yes"):
                message = "Cancelled."
                continue
            try:
                apply_router_change(
                    base,
                    username,
                    password,
                    "Wi-Fi MAC filter",
                    lambda opener, m=mac, s=ssid, n=name: add_wlan_mac_rule(
                        opener, base, m, s, n
                    ),
                )
                report = refresh(report)
                fresh_state = (report or {}).get("filter")
                if not isinstance(fresh_state, dict) or not wlan_rule_exists(
                    fresh_state, mac, ssid
                ):
                    raise RuntimeError("router did not accept the new rule")
                message = f"Added {verb} rule: {mac} on {ssid} ({display_name})."
            except Exception as exc:
                logger.error("Failed to add Wi-Fi MAC rule: %s", exc)
                report = refresh(report)
                message = f"FAILED: {sanitize_display_text(exc)}"
            continue

        if choice == "3":
            if not rules:
                message = "No MAC filter rules to remove."
                continue
            print()
            for idx, rule in enumerate(rules, 1):
                print(
                    f"    {idx}) {sanitize_display_text(rule.get('ssid')) or '?'}  "
                    f"{sanitize_display_text(rule.get('mac')) or '?'}  "
                    f"{sanitize_display_text(rule.get('device_name')) or '-'}"
                )
            index = pick_index(len(rules), "rule")
            if index is None:
                message = "Cancelled."
                continue
            rule = rules[index]
            problem = mac_filter_remove_problem(state, rule, current_protected(report))
            if problem:
                message = problem
                continue
            mac = sanitize_display_text(rule.get("mac")) or "?"
            ssid = sanitize_display_text(rule.get("ssid")) or "?"
            rule_name = sanitize_display_text(rule.get("device_name")) or mac
            domain = str(rule.get("domain") or "")
            try:
                answer = read_key(
                    f"  Remove rule for {rule_name} "
                    f"({mac}) on {ssid}? [y/N]: "
                )
            except (EOFError, KeyboardInterrupt):
                answer = ""
            if answer not in ("y", "yes"):
                message = "Cancelled."
                continue
            try:
                apply_router_change(
                    base,
                    username,
                    password,
                    "Wi-Fi MAC filter",
                    lambda opener, d=domain: delete_wlan_mac_rule(opener, base, d),
                )
                report = refresh(report)
                fresh_state = (report or {}).get("filter")
                still_there = isinstance(fresh_state, dict) and any(
                    str(item.get("domain")) == domain
                    for item in _filter_rules(fresh_state)
                )
                if still_there:
                    raise RuntimeError("router still lists the removed rule")
                message = f"Removed rule: {mac} on {ssid}."
            except Exception as exc:
                logger.error("Failed to remove Wi-Fi MAC rule: %s", exc)
                report = refresh(report)
                message = f"FAILED: {sanitize_display_text(exc)}"
            continue

        if choice == "4":
            if enabled:
                try:
                    answer = read_key(
                        "  Disable Wi-Fi MAC filter (rules stay saved but stop "
                        "applying)? [y/N]: "
                    )
                except (EOFError, KeyboardInterrupt):
                    answer = ""
                if answer not in ("y", "yes"):
                    message = "Cancelled."
                    continue
                target_enabled = False
            else:
                if policy == "whitelist":
                    problem = mac_filter_whitelist_problem(state, current_protected(report))
                    if problem:
                        message = problem
                        continue
                    prompt = (
                        "  Enable Wi-Fi MAC filter in whitelist mode? Only listed "
                        "devices will be allowed. [y/N]: "
                    )
                else:
                    prompt = (
                        "  Enable Wi-Fi MAC filter in blacklist mode? Listed "
                        "devices will be blocked. [y/N]: "
                    )
                try:
                    answer = read_key(prompt)
                except (EOFError, KeyboardInterrupt):
                    answer = ""
                if answer not in ("y", "yes"):
                    message = "Cancelled."
                    continue
                target_enabled = True
            try:
                apply_router_change(
                    base,
                    username,
                    password,
                    "Wi-Fi MAC filter",
                    lambda opener, e=target_enabled, p=policy: set_wlan_mac_filter_state(
                        opener, base, enabled=e, policy=p
                    ),
                )
                report = refresh(report)
                fresh_state = (report or {}).get("filter")
                if (
                    not isinstance(fresh_state, dict)
                    or bool(fresh_state.get("enabled")) != target_enabled
                    or str(fresh_state.get("policy") or "blacklist") != policy
                ):
                    raise RuntimeError("router state did not change as requested")
                message = (
                    "Wi-Fi MAC filter enabled."
                    if target_enabled
                    else "Wi-Fi MAC filter disabled."
                )
            except Exception as exc:
                logger.error("Failed to update Wi-Fi MAC filter: %s", exc)
                report = refresh(report)
                message = f"FAILED: {sanitize_display_text(exc)}"
            continue

        if choice == "5":
            target_policy = "blacklist" if policy == "whitelist" else "whitelist"
            if target_policy == "whitelist":
                problem = mac_filter_whitelist_problem(state, current_protected(report))
                if problem:
                    message = problem
                    continue
                prompt = (
                    "  Switch policy to whitelist (only listed devices allowed)? "
                    "[y/N]: "
                )
            else:
                prompt = (
                    "  Switch policy to blacklist (listed devices blocked)? "
                    "[y/N]: "
                )
            try:
                answer = read_key(prompt)
            except (EOFError, KeyboardInterrupt):
                answer = ""
            if answer not in ("y", "yes"):
                message = "Cancelled."
                continue
            try:
                apply_router_change(
                    base,
                    username,
                    password,
                    "Wi-Fi MAC filter",
                    lambda opener, p=target_policy: set_wlan_mac_filter_state(
                        opener, base, enabled=enabled, policy=p
                    ),
                )
                report = refresh(report)
                fresh_state = (report or {}).get("filter")
                if (
                    not isinstance(fresh_state, dict)
                    or str(fresh_state.get("policy") or "blacklist") != target_policy
                    or bool(fresh_state.get("enabled")) != enabled
                ):
                    raise RuntimeError("router policy did not change as requested")
                message = f"Wi-Fi MAC filter policy set to {target_policy}."
            except Exception as exc:
                logger.error("Failed to switch Wi-Fi MAC filter policy: %s", exc)
                report = refresh(report)
                message = f"FAILED: {sanitize_display_text(exc)}"
            continue

        if choice == "6":
            print()
            try:
                raw_mac = read_line("  MAC address (e.g. aa:bb:cc:dd:ee:ff): ")
                mac = normalize_mac(raw_mac)
                if mac is None:
                    message = (
                        f"Invalid MAC address: {sanitize_display_text(raw_mac)!r}"
                    )
                    continue
                raw_ssid = read_line("  SSID (1-8 or SSID-N) [SSID-1]: ")
                ssid = normalize_wlan_ssid(raw_ssid or "SSID-1")
                if ssid is None:
                    message = f"Invalid SSID: {sanitize_display_text(raw_ssid)!r}"
                    continue
                if wlan_rule_exists(state, mac, ssid):
                    message = f"Rule already exists for {mac} on {ssid}."
                    continue
                problem = mac_filter_add_problem(state, mac, current_protected(report))
                if problem:
                    message = problem
                    continue
                raw_name = read_line("  Device name (optional): ")
            except (EOFError, KeyboardInterrupt):
                print()
                return
            name = sanitize_rule_name(raw_name, mac)
            display_name = sanitize_display_text(raw_name) or mac
            verb = "allow" if policy == "whitelist" else "block"
            try:
                answer = read_key(
                    f"  Add {verb} rule {mac} on {ssid} ({display_name})? [y/N]: "
                )
            except (EOFError, KeyboardInterrupt):
                answer = ""
            if answer not in ("y", "yes"):
                message = "Cancelled."
                continue
            try:
                apply_router_change(
                    base,
                    username,
                    password,
                    "Wi-Fi MAC filter",
                    lambda opener, m=mac, s=ssid, n=name: add_wlan_mac_rule(
                        opener, base, m, s, n
                    ),
                )
                report = refresh(report)
                fresh_state = (report or {}).get("filter")
                if not isinstance(fresh_state, dict) or not wlan_rule_exists(
                    fresh_state, mac, ssid
                ):
                    raise RuntimeError("router did not accept the new rule")
                message = f"Added {verb} rule: {mac} on {ssid} ({display_name})."
            except Exception as exc:
                logger.error("Failed to add Wi-Fi MAC rule: %s", exc)
                report = refresh(report)
                message = f"FAILED: {sanitize_display_text(exc)}"
            continue

        message = "Invalid choice (use 1-6, or 0 to go back)."


def ensure_no_symlink_components(path: pathlib.Path, label: str) -> None:
    """Reject any existing symlink component in an absolute path."""
    expanded = pathlib.Path(os.path.abspath(os.path.expanduser(str(path))))
    current = pathlib.Path(expanded.anchor)
    for part in expanded.parts[1:]:
        current = current / part
        if current.is_symlink():
            raise RuntimeError(f"{label} must not use a symlink path component: {current}")


def read_history_lines(max_bytes: int = 1_000_000) -> list[str]:
    """Read history securely: reject symlinks/non-regular files and cap size."""
    if not HISTORY_FILE.exists() and not HISTORY_FILE.is_symlink():
        return []
    ensure_no_symlink_components(HISTORY_FILE, "history file")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(HISTORY_FILE, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise OSError("history path is not a regular file")
        with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as fh:
            fd = -1
            data = fh.read(max_bytes)
    finally:
        if fd >= 0:
            os.close(fd)
    return [line for line in data.splitlines() if line.strip()]


def load_recent_ips(limit: int = 5) -> list[str]:
    if limit <= 0:
        return []
    ips: list[str] = []
    try:
        lines = read_history_lines()
    except Exception:
        return []
    for line in reversed(lines):
        parts = line.split()
        # Expected: YYYY-MM-DD HH:MM:SS  old -> new  (mode, Xs)
        if "->" in parts:
            idx = parts.index("->")
            if idx + 1 < len(parts):
                ip = parts[idx + 1]
                if ip not in ips:
                    ips.append(ip)
                if len(ips) >= limit:
                    break
    return ips


def ensure_state_dir() -> pathlib.Path:
    ensure_no_symlink_components(STATE_DIR, "state directory")
    if STATE_DIR.is_symlink():
        raise RuntimeError(f"State directory must not be a symlink: {STATE_DIR}")
    STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    st = os.lstat(STATE_DIR)
    if not stat.S_ISDIR(st.st_mode):
        raise RuntimeError(f"State path is not a directory: {STATE_DIR}")
    if st.st_uid != os.getuid():
        raise RuntimeError(f"State directory is owned by uid {st.st_uid}: {STATE_DIR}")
    if stat.S_IMODE(st.st_mode) & 0o077:
        os.chmod(STATE_DIR, 0o700)
    return STATE_DIR


def trim_history_file(max_lines: int | None = None) -> None:
    """Keep the history file bounded with an atomic, private rewrite."""
    if max_lines is None:
        max_lines = HISTORY_MAX_LINES
    try:
        lines = read_history_lines()
        if len(lines) <= max_lines:
            return
        ensure_state_dir()
        fd, tmp_name = tempfile.mkstemp(prefix=".ip_history.", dir=str(STATE_DIR))
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fd = -1
                fh.write("\n".join(lines[-max_lines:]) + "\n")
            os.replace(tmp_name, HISTORY_FILE)
        except Exception:
            if fd >= 0:
                os.close(fd)
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except Exception as exc:
        logger.warning("Could not trim IP history: %s", exc)


def parse_exclude_filters(raw_values: list[str]) -> tuple[tuple[str, object], ...]:
    """Validate --exclude-prefix entries (IP, CIDR, or dotted prefix like 100.64.)."""
    filters: list[tuple[str, object]] = []
    for raw in raw_values:
        value = raw.strip()
        if not value:
            continue
        try:
            if "/" in value:
                filters.append(("network", ipaddress.ip_network(value, strict=False)))
            elif value.endswith("."):
                octets = value[:-1].split(".")
                if not (1 <= len(octets) <= 3) or any(
                    not octet.isdigit() or not 0 <= int(octet) <= 255 for octet in octets
                ):
                    raise ValueError("invalid dotted IPv4 prefix")
                filters.append(("prefix", value))
            elif value.endswith(":"):
                if value == ":":
                    raise ValueError("empty IPv6 prefix")
                ipaddress.ip_network(value + ":", strict=False)
                filters.append(("prefix", value.lower()))
            else:
                ipaddress.ip_address(value)
                filters.append(("address", value))
        except ValueError as exc:
            raise ValueError(
                f"Invalid --exclude-prefix value {raw!r}: use an IP, CIDR, or dotted prefix such as 100.64. or 100.64.0.0/10"
            ) from exc
    return tuple(filters)


def ip_is_excluded(ip: str, filters: tuple[tuple[str, object], ...]) -> bool:
    if not filters:
        return False
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False
    for kind, value in filters:
        if kind == "network":
            if addr.version == value.version and addr in value:
                return True
        elif kind == "address":
            if addr == ipaddress.ip_address(value):
                return True
        elif kind == "prefix" and ip.lower().startswith(value):
            return True
    return False


def append_ip_history(old_ip: str | None, new_ip: str, mode: str, elapsed: float) -> None:
    try:
        ensure_state_dir()
        ts = time.strftime("%Y-%m-%d %H:%M:%S")
        line = f"{ts}  {old_ip or 'unknown'} -> {new_ip}  ({mode}, {format_duration(elapsed)})\n"
        flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(HISTORY_FILE, flags, 0o600)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
                raise OSError("history path is not a regular file owned by the current user")
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as fh:
                fd = -1
                fh.write(line)
        finally:
            if fd >= 0:
                os.close(fd)
        trim_history_file()
    except Exception as exc:
        logger.warning("Could not write IP history: %s", exc)


HISTORY_LINE_RE = re.compile(
    r"^(?P<timestamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\s+"
    r"(?P<old>\S+)\s+->\s+(?P<new>\S+)\s+"
    r"\((?P<mode>[^,()]+),\s*(?P<duration>[^()]+)\)\s*$"
)


def parse_history_line(line: str) -> dict[str, str] | None:
    match = HISTORY_LINE_RE.match(line.strip())
    if not match:
        return None
    parsed = match.groupdict()
    parsed["mode"] = parsed["mode"].strip()
    parsed["duration"] = parsed["duration"].strip()
    return parsed


LOG_IP_LINE_RE = re.compile(
    r"^(?P<timestamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) \[[^\]]+\] "
    r"(?:"
    r"(?:Current|Checked) public IP \([^)]*\): (?P<ip>[0-9A-Fa-f:.]+)"
    r"|Old IP: \S+ \| New IP: (?P<new_ip>[0-9A-Fa-f:.]+)"
    r")"
)


def _parse_local_timestamp(text: str) -> float | None:
    try:
        return time.mktime(time.strptime(text, "%Y-%m-%d %H:%M:%S"))
    except (OverflowError, ValueError):
        return None


def _valid_cached_public_ip(text: str) -> bool:
    try:
        addr = ipaddress.ip_address(text.strip())
    except ValueError:
        return False
    return is_plausible_public_ip(addr)


def _read_log_tail(path_text: str, max_bytes: int = 131_072) -> str:
    """Best-effort safe read of the log tail for local startup caching."""
    if not path_text:
        return ""
    path = pathlib.Path(path_text).expanduser()
    try:
        if not path.exists() and not path.is_symlink():
            return ""
        ensure_no_symlink_components(path, "log file")
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(path, flags)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                return ""
            if st.st_size > max_bytes:
                os.lseek(fd, st.st_size - max_bytes, os.SEEK_SET)
            with os.fdopen(fd, "r", encoding="utf-8", errors="replace") as fh:
                fd = -1
                return fh.read(max_bytes)
        finally:
            if fd >= 0:
                os.close(fd)
    except Exception:
        return ""


def load_cached_public_ip(
    log_file: str | None = None,
    now: float | None = None,
) -> str | None:
    """Load the last known public IP from local history/log without network I/O."""
    history_ip: str | None = None
    history_ts: float | None = None
    try:
        for line in reversed(read_history_lines()):
            parsed = parse_history_line(line)
            if not parsed:
                continue
            candidate = parsed["new"].strip()
            if _valid_cached_public_ip(candidate):
                history_ip = candidate
                history_ts = _parse_local_timestamp(parsed["timestamp"])
            break
    except Exception:
        pass

    log_ip: str | None = None
    log_ts: float | None = None
    log_text = _read_log_tail(log_file if log_file is not None else DEFAULT_LOG_FILE)
    for line in reversed(log_text.splitlines()):
        match = LOG_IP_LINE_RE.match(line.strip())
        if not match:
            continue
        candidate = (match.group("ip") or match.group("new_ip") or "").strip()
        if not _valid_cached_public_ip(candidate):
            continue
        log_ip = candidate
        log_ts = _parse_local_timestamp(match.group("timestamp"))
        break

    if history_ip and log_ip:
        if history_ip == log_ip:
            return history_ip
        if history_ts is not None and log_ts is not None and history_ts > log_ts:
            return history_ip
        return log_ip
    return history_ip or log_ip


def format_history_duration(raw: str) -> str:
    """Normalize a stored history duration for display (whole seconds)."""
    text = sanitize_display_text(raw)
    if re.fullmatch(r"<[0-9]+(?:\.[0-9]+)?s", text):
        return "<1s"
    match = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)s", text)
    if match:
        return format_duration(float(match.group(1)))
    return text


def last_action_durations() -> dict[str, float]:
    """Return the latest recorded duration per rotation mode from history."""
    durations: dict[str, float] = {}
    try:
        lines = read_history_lines()
    except Exception:
        return durations
    for line in reversed(lines):
        parsed = parse_history_line(line)
        if not parsed:
            continue
        mode = parsed["mode"].lower()
        if mode not in ("wan", "reboot") or mode in durations:
            continue
        raw_duration = parsed["duration"].strip()
        if re.fullmatch(r"<[0-9]+(?:\.[0-9]+)?s", raw_duration):
            durations[mode] = 0.5
        else:
            match = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)s", raw_duration)
            if match:
                durations[mode] = float(match.group(1))
        if len(durations) == 2:
            break
    return durations


def current_ip_session(
    current_ip: str | None, now: float | None = None
) -> dict[str, object] | None:
    if not current_ip:
        return None
    try:
        lines = read_history_lines()
    except Exception:
        return None
    for line in reversed(lines):
        parsed = parse_history_line(line)
        if not parsed or parsed["new"] != current_ip:
            continue
        try:
            changed_at = time.mktime(
                time.strptime(parsed["timestamp"], "%Y-%m-%d %H:%M:%S")
            )
        except (OverflowError, ValueError):
            return {
                "timestamp": parsed["timestamp"],
                "mode": parsed["mode"],
                "age_s": None,
            }
        reference = time.time() if now is None else now
        return {
            "timestamp": parsed["timestamp"],
            "mode": parsed["mode"],
            "age_s": max(0, int(reference - changed_at)),
        }
    return None


def ip_session_fields(current_ip: str | None) -> tuple[str, str]:
    session = current_ip_session(current_ip)
    if not session:
        return "not recorded", "unknown"
    changed = sanitize_display_text(session.get("timestamp") or "not recorded")
    mode = sanitize_display_text(session.get("mode") or "").strip()
    if mode:
        changed += f" ({mode})"
    age_s = session.get("age_s")
    age_text = format_uptime(age_s) if isinstance(age_s, int) else "unknown"
    return changed, age_text


def _effective_uptime_s(
    device_info: dict[str, object] | None,
    key: str,
    reference: float,
) -> int | None:
    if not isinstance(device_info, dict):
        return None
    value = device_info.get(key)
    if not isinstance(value, int):
        return None
    fetched_at = device_info.get("fetched_at")
    elapsed = 0.0
    if isinstance(fetched_at, (int, float)):
        elapsed = max(0.0, reference - float(fetched_at))
    return max(0, int(value + elapsed))


def _uptime_start_at(
    device_info: dict[str, object] | None,
    key: str,
    reference: float,
) -> float | None:
    if not isinstance(device_info, dict):
        return None
    value = device_info.get(key)
    if not isinstance(value, int):
        return None
    fetched_at = device_info.get("fetched_at")
    anchor = (
        float(fetched_at)
        if isinstance(fetched_at, (int, float))
        else reference
    )
    return max(0.0, anchor - value)


def ip_session_display(
    current_ip: str | None,
    device_info: dict[str, object] | None = None,
    now: float | None = None,
) -> tuple[str, str]:
    reference = time.time() if now is None else now
    associated_ip = (
        device_info.get("ip_session_for_ip") if isinstance(device_info, dict) else None
    )
    ip_matches = not associated_ip or not current_ip or associated_ip == current_ip
    ip_uptime_s = (
        _effective_uptime_s(device_info, "ip_uptime_s", reference)
        if ip_matches
        else None
    )
    if ip_uptime_s is not None:
        changed_at = _uptime_start_at(device_info, "ip_uptime_s", reference)
        if changed_at is None:
            changed_at = max(0.0, reference - ip_uptime_s)
        changed = time.strftime(
            "%Y-%m-%d %H:%M:%S", time.localtime(changed_at)
        )
        return changed, format_uptime(ip_uptime_s)
    return ip_session_fields(current_ip)


def format_device_uptime(
    device_info: dict[str, object] | None, now: float | None = None
) -> tuple[str, str]:
    if not isinstance(device_info, dict):
        return "unavailable", "unknown"
    reference = time.time() if now is None else now
    uptime_s = _effective_uptime_s(device_info, "uptime_s", reference)
    if uptime_s is not None:
        boot_at = _uptime_start_at(device_info, "uptime_s", reference)
        if boot_at is None:
            boot_at = max(0.0, reference - uptime_s)
        boot_text = time.strftime(
            "%Y-%m-%d %H:%M:%S", time.localtime(boot_at)
        )
        return format_uptime(uptime_s), boot_text
    uptime = sanitize_display_text(device_info.get("uptime") or "")
    if uptime:
        return uptime, "unknown"
    return "unavailable", "unknown"


def compact_timestamp(value: str, now: float | None = None) -> str:
    """Shorten a full local timestamp for the compact menu header.

    Today's timestamps show only HH:MM:SS; older ones show MM-DD HH:MM.
    Non-timestamp values (``unknown``, ``not recorded``) pass through.
    """
    text = sanitize_display_text(value)
    match = re.fullmatch(
        r"(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2})(?:\s+\([^)]*\))?", text
    )
    if not match:
        return text
    reference = time.time() if now is None else now
    day, clock = match.groups()
    if day == time.strftime("%Y-%m-%d", time.localtime(reference)):
        return clock
    return f"{day[5:]} {clock[:5]}"


def format_home_header(
    current_ip: str | None,
    device_info: dict[str, object] | None = None,
    now: float | None = None,
) -> str:
    """Return the single-line compact home header: model · IP · time on IP."""
    reference = time.time() if now is None else now
    safe_ip = sanitize_display_text(current_ip)
    _, age_text = ip_session_display(current_ip, device_info, now=reference)
    safe_age = sanitize_display_text(age_text)
    line = f"Huawei {EXPECTED_MODEL} · {safe_ip or 'IP unknown'}"
    if safe_ip and safe_age and safe_age not in ("unknown", "unavailable"):
        line += f" · {safe_age}"
    return line


def show_ip_history(count: int = 10, current_ip: str | None = None) -> None:
    print()
    print(color("================================", "36"))
    print(color(f"  Recent IP History (last {count})", "1;36"))
    print(color("--------------------------------", "36"))
    lines: list[str] = []
    read_error = None
    try:
        lines = [sanitize_display_text(line) for line in read_history_lines()]
    except Exception as exc:
        read_error = sanitize_display_text(exc)
    safe_current_ip = sanitize_display_text(current_ip)
    if read_error:
        print(f"  Could not read IP history: {read_error}")
    elif not lines:
        print("  No IP history recorded yet.")
    else:
        selected = lines[-max(1, count):]
        parsed_selected = [parse_history_line(line) for line in selected]
        transitions = [
            f"{parsed['old']} -> {parsed['new']}"
            for parsed in parsed_selected
            if parsed
        ]
        transition_width = max(
            [len("Previous -> New IP"), *(len(text) for text in transitions)]
        )
        header = (
            f"  {'Time':<19}  {'Previous -> New IP':<{transition_width}}  "
            f"{'Mode':<6} Duration"
        )
        current_index: int | None = None
        if safe_current_ip:
            for index in range(len(parsed_selected) - 1, -1, -1):
                parsed = parsed_selected[index]
                if parsed and parsed["new"] == safe_current_ip:
                    current_index = index
                    break
        print(color(header, "1"))
        for index, (line, parsed) in enumerate(zip(selected, parsed_selected)):
            if not parsed:
                print(f"  {line}")
                continue
            transition = f"{parsed['old']} -> {parsed['new']}"
            row = (
                f"  {parsed['timestamp']:<19}  {transition:<{transition_width}}  "
                f"{parsed['mode']:<6} {format_history_duration(parsed['duration'])}"
            )
            if current_index == index:
                print(color(row + "  <- current", "1;32"))
            else:
                print(row)
        if safe_current_ip:
            recorded = {
                ip
                for parsed in (parse_history_line(line) for line in lines)
                if parsed
                for ip in (parsed["old"], parsed["new"])
            }
            if safe_current_ip not in recorded:
                print(
                    color(
                        f"  Warning: current IP {safe_current_ip} is not in recorded history.",
                        "33",
                    )
                )
    print(color("================================", "36"))


class SecureRotatingFileHandler(RotatingFileHandler):
    """RotatingFileHandler that opens files with O_NOFOLLOW, owner checks, and 0600."""

    def _open(self):
        flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(self.baseFilename, flags, 0o600)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise OSError(f"log path is not a regular file: {self.baseFilename}")
            if st.st_uid != os.getuid():
                raise OSError(f"log file is owned by uid {st.st_uid}: {self.baseFilename}")
            os.fchmod(fd, 0o600)
        except Exception:
            os.close(fd)
            raise
        return os.fdopen(fd, self.mode, encoding=self.encoding, errors=self.errors)


def setup_logging(
    log_file: str,
    stream=None,
    *,
    console_level: int | None = logging.INFO,
) -> None:
    logger.setLevel(logging.INFO)
    for handler in list(logger.handlers):
        try:
            handler.close()
        except Exception:
            pass
    logger.handlers.clear()
    logger.propagate = False
    formatter = logging.Formatter("%(asctime)s [%(levelname)s] %(message)s", "%Y-%m-%d %H:%M:%S")

    if console_level is not None:
        stream_handler = logging.StreamHandler(sys.stdout if stream is None else stream)
        stream_handler.setLevel(console_level)
        stream_handler.setFormatter(formatter)
        logger.addHandler(stream_handler)

    if log_file:
        path = pathlib.Path(log_file).expanduser()
        try:
            if os.path.abspath(str(path.parent)) == os.path.abspath(str(STATE_DIR)):
                ensure_state_dir()
            else:
                ensure_no_symlink_components(path.parent, "log directory")
                path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            ensure_no_symlink_components(path, "log file")
            if path.is_symlink():
                raise RuntimeError("log path is a symlink")
            if path.exists():
                st = os.stat(path)
                if not stat.S_ISREG(st.st_mode):
                    raise RuntimeError("log path is not a regular file")
                if st.st_uid != os.getuid():
                    raise RuntimeError(f"log file is owned by uid {st.st_uid}")
            file_handler = SecureRotatingFileHandler(
                path,
                mode="a",
                maxBytes=LOG_MAX_BYTES,
                backupCount=LOG_BACKUP_COUNT,
                encoding="utf-8",
            )
        except Exception as exc:
            logger.warning("Could not open log file %s: %s", path, exc)
            return
        file_handler.setFormatter(formatter)
        logger.addHandler(file_handler)


def acquire_lock():
    """Hold an exclusive non-blocking flock for the lifetime of the process."""
    ensure_state_dir()
    flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(LOCK_FILE, flags, 0o600)
    except OSError as exc:
        raise RuntimeError(f"Cannot open lock file {LOCK_FILE}: {exc}") from exc
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise RuntimeError(f"Lock path is not a regular file: {LOCK_FILE}")
        if st.st_uid != os.getuid():
            raise RuntimeError(f"Lock file is owned by uid {st.st_uid}: {LOCK_FILE}")
        os.fchmod(fd, 0o600)
    except Exception:
        os.close(fd)
        raise
    fh = os.fdopen(fd, "r+", encoding="utf-8")
    try:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        fh.close()
        raise RuntimeError(f"Another instance is already running (lock: {LOCK_FILE})")
    fh.seek(0)
    fh.truncate()
    fh.write(f"{os.getpid()}\n")
    fh.flush()
    return fh


def resolve_ca_cert(explicit: pathlib.Path | str | None = None) -> pathlib.Path | None:
    """Resolve the router CA certificate (explicit, configured, or auto-detected)."""
    if explicit is not None and str(explicit) != "":
        candidate = pathlib.Path(explicit).expanduser()
        if not candidate.is_file():
            raise RuntimeError(f"Router CA certificate not found: {candidate}")
        return candidate
    if CONFIGURED_CA_CERT is not None:
        candidate = pathlib.Path(CONFIGURED_CA_CERT).expanduser()
        if not candidate.is_file():
            raise RuntimeError(f"Configured router CA certificate not found: {candidate}")
        return candidate
    if DEFAULT_CA_CERT.is_file():
        return DEFAULT_CA_CERT
    return None


def router_ssl_context(ca_cert: pathlib.Path | str | None = None) -> ssl.SSLContext:
    """TLS context for the LAN router using a locally trusted CA certificate.

    Uses an explicit --ca-cert/ROUTER_CA_CERT value or auto-detects
    ~/.config/home-router-tls/ca.crt. Hostname/IP verification stays enabled.
    Falls back to the legacy unverified context only when no CA certificate is
    available, with a warning. Public-IP providers always use full verification.
    """
    ca_path = resolve_ca_cert(ca_cert)
    ctx = ssl.create_default_context()
    if ca_path is not None:
        try:
            ctx.load_verify_locations(cafile=str(ca_path))
        except Exception as exc:
            raise RuntimeError(
                f"Could not load router CA certificate {ca_path}: {exc}"
            ) from exc
        ctx.check_hostname = True
        ctx.verify_mode = ssl.CERT_REQUIRED
        return ctx
    logger.warning(
        "Router TLS verification disabled: no CA certificate found. "
        "Place it at %s or pass --ca-cert PATH.",
        DEFAULT_CA_CERT,
    )
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    return ctx


class HttpsOnlyRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse redirects that would downgrade router credentials to plain HTTP."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urllib.parse.urlparse(newurl).scheme.lower() != "https":
            raise urllib.error.HTTPError(
                req.full_url,
                code,
                "Refusing redirect to non-HTTPS URL",
                headers,
                fp,
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class KeepAliveHTTPSHandler(urllib.request.HTTPSHandler):
    """HTTPS handler that reuses one persistent TLS connection per host.

    The HG8145V5's embedded TLS stack takes ~0.6s per handshake, while
    stdlib urllib forces ``Connection: close`` on every request. Router pages
    and token calls are tiny, so responses are read fully into memory (bounded)
    and the connection is pooled for the next request on the same opener.
    Non-idempotent POSTs are never retried automatically; only a stale pooled
    connection for GET/HEAD is retried once on a fresh connection.
    """

    def __init__(self, context: ssl.SSLContext | None = None) -> None:
        super().__init__(context=context)
        self._connections: dict[
            tuple[str, int], http.client.HTTPSConnection
        ] = {}
        self._lock = threading.Lock()

    def close(self) -> None:
        with self._lock:
            connections = list(self._connections.values())
            self._connections.clear()
        for connection in connections:
            try:
                connection.close()
            except Exception:
                pass

    def do_open(self, http_class, req, **http_conn_args):
        with self._lock:
            return self._do_open_locked(http_class, req, http_conn_args)

    def _do_open_locked(self, http_class, req, http_conn_args):
        host = req.host
        if not host:
            raise urllib.error.URLError("no host given")

        headers = dict(req.unredirected_hdrs)
        headers.update(req.headers)
        headers = {name.title(): val for name, val in headers.items()}
        headers["Connection"] = "keep-alive"

        key = (host, id(http_conn_args.get("context")))
        method = req.get_method()
        for attempt in (0, 1):
            connection = self._connections.pop(key, None)
            fresh = connection is None
            if fresh:
                connection = http_class(
                    host, timeout=req.timeout, **http_conn_args
                )
                connection.set_debuglevel(self._debuglevel)
            else:
                timeout = getattr(req, "timeout", None)
                if isinstance(timeout, (int, float)) or timeout is None:
                    connection.timeout = timeout
                    if connection.sock is not None:
                        try:
                            connection.sock.settimeout(timeout)
                        except OSError:
                            pass

            if req._tunnel_host:
                tunnel_headers = {}
                proxy_auth_hdr = "Proxy-Authorization"
                if proxy_auth_hdr in headers:
                    tunnel_headers[proxy_auth_hdr] = headers[proxy_auth_hdr]
                    del headers[proxy_auth_hdr]
                connection.set_tunnel(req._tunnel_host, headers=tunnel_headers)

            try:
                try:
                    connection.request(
                        method,
                        req.selector,
                        req.data,
                        headers,
                        encode_chunked=req.has_header("Transfer-encoding"),
                    )
                except OSError as err:
                    raise urllib.error.URLError(err) from err
                response = connection.getresponse()
                body = response.read(MAX_KEEPALIVE_RESPONSE_BYTES)
                reusable = (
                    len(body) < MAX_KEEPALIVE_RESPONSE_BYTES
                    and not response.will_close
                    and connection.sock is not None
                )
                status = response.status
                reason = response.reason
                response_headers = response.headers
            except (OSError, http.client.HTTPException) as err:
                try:
                    connection.close()
                except Exception:
                    pass
                if (
                    not fresh
                    and method in ("GET", "HEAD")
                    and attempt == 0
                ):
                    continue
                if isinstance(err, urllib.error.URLError):
                    raise
                raise urllib.error.URLError(err) from err
            except BaseException:
                try:
                    connection.close()
                except Exception:
                    pass
                raise

            if reusable:
                self._connections[key] = connection
            else:
                try:
                    connection.close()
                except Exception:
                    pass

            result = urllib.response.addinfourl(
                io.BytesIO(body),
                response_headers,
                req.get_full_url(),
                status,
            )
            result.msg = reason
            return result

        raise urllib.error.URLError("request failed")


def close_router_connections(opener: object) -> None:
    """Close any pooled router TLS connections held by an opener."""
    for handler in getattr(opener, "handlers", ()):
        if isinstance(handler, KeepAliveHTTPSHandler):
            handler.close()


def build_opener(
    ca_cert: pathlib.Path | str | None = None,
) -> tuple[urllib.request.OpenerDirector, http.cookiejar.CookieJar]:
    ctx = router_ssl_context(ca_cert)
    cj = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(
        HttpsOnlyRedirectHandler(),
        KeepAliveHTTPSHandler(context=ctx),
        urllib.request.HTTPCookieProcessor(cj),
    )
    return opener, cj


def strip_token(raw: bytes) -> str:
    return raw.decode("utf-8", errors="ignore").strip().lstrip("\ufeff")


def fetch_login_status(opener: urllib.request.OpenerDirector, base: str) -> dict[str, str]:
    """Read LockLeftTime / LoginTimes / FailStat from the login page for diagnostics."""
    info: dict[str, str] = {}
    try:
        with opener.open(f"{base}/", timeout=10) as resp:
            html = resp.read().decode("utf-8", errors="ignore")
        for key in ("FailStat", "LoginTimes", "LockLeftTime", "errloginlockNum"):
            m = re.search(rf"var\s+{key}\s*=\s*['\"]?(\d+)['\"]?", html)
            if m:
                info[key] = m.group(1)
    except Exception:
        pass
    return info


def has_session_cookie(cj: http.cookiejar.CookieJar) -> bool:
    return any("sid=" in c.value for c in cj if c.name in ("CookieHttps", "Cookie"))


class LoginFailedError(RuntimeError):
    """Raised when a login attempt is rejected; callers must not retry blindly."""


def login(
    opener: urllib.request.OpenerDirector,
    cj: http.cookiejar.CookieJar,
    base: str,
    username: str,
    password: str,
) -> None:
    hostname = urllib.parse.urlparse(base).hostname or "192.168.100.1"
    # Drop any stale session cookie so a rejected re-login cannot look successful.
    cj.clear()

    req = urllib.request.Request(f"{base}{LOGIN_TOKEN_PATH}", method="POST", data=b"")
    req.add_header("Referer", f"{base}/")
    with opener.open(req, timeout=10) as resp:
        token = strip_token(resp.read())

    if not token:
        raise RuntimeError(f"Failed to retrieve login token from {LOGIN_TOKEN_PATH}")

    cj.set_cookie(
        http.cookiejar.Cookie(
            version=0,
            name="Cookie",
            value="body:Language:english:id=-1",
            port=None,
            port_specified=False,
            domain=hostname,
            domain_specified=False,
            domain_initial_dot=False,
            path="/",
            path_specified=True,
            secure=False,
            expires=None,
            discard=True,
            comment=None,
            comment_url=None,
            rest={},
        )
    )

    payload = urllib.parse.urlencode(
        {
            "UserName": username,
            "PassWord": base64.b64encode(password.encode("utf-8")).decode("ascii"),
            "Language": "english",
            "x.X_HW_Token": token,
        }
    ).encode("utf-8")
    req = urllib.request.Request(f"{base}/login.cgi", data=payload, method="POST")
    req.add_header("Referer", f"{base}/")
    with opener.open(req, timeout=10) as resp:
        resp.read()

    if not has_session_cookie(cj):
        status = fetch_login_status(opener, base)
        details = []
        if status.get("FailStat") == "1":
            details.append("FailStat=1 (login temporarily refused/locked)")
        lock_left = int(status.get("LockLeftTime", "0") or "0")
        if lock_left > 0:
            details.append(f"locked out for {lock_left}s")
        if "LoginTimes" in status:
            limit = status.get("errloginlockNum", "3")
            details.append(f"failed attempts: {status['LoginTimes']}/{limit}")
        extra = f" ({', '.join(details)})" if details else ""
        raise LoginFailedError(
            f"Login failed: no session cookie returned{extra}. "
            "Not retrying to avoid locking the router account."
        )


def get_public_ip(timeout: float = 6.0, deadline: float | None = None) -> tuple[str, str]:
    """Fetch and validate the current public IP with fallback providers.

    Each provider request is capped at the remaining deadline so one poll cannot
    overshoot --timeout by the sum of all provider timeouts.
    """
    last_error = None
    for url in IP_CHECK_URLS:
        request_timeout = timeout
        if deadline is not None:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise RuntimeError("Timed out waiting for public IP check")
            request_timeout = max(0.2, min(timeout, remaining))
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "curl/8.0"})
            with urllib.request.urlopen(
                req, timeout=request_timeout, context=ssl.create_default_context()
            ) as resp:
                text = resp.read(128).decode("utf-8", errors="replace").strip()
            addr = ipaddress.ip_address(text)
            if not is_plausible_public_ip(addr):
                raise ValueError(f"implausible public IP {text!r}")
            return str(addr), url
        except Exception as exc:
            last_error = f"{url}: {exc}"
    raise RuntimeError(f"All IP check services failed (last: {last_error})")


def wait_for_public_ip(deadline: float, poll_interval: float = 2.5) -> tuple[str, str] | None:
    """Poll public IP providers directly until internet connectivity returns."""
    while time.time() < deadline:
        try:
            return get_public_ip(timeout=5, deadline=deadline)
        except Exception:
            remaining = deadline - time.time()
            if remaining <= 0:
                break
            time.sleep(min(poll_interval, remaining))
    return None


def extract_onttoken(html: str) -> str | None:
    """Extract hidden input onttoken value regardless of HTML attribute order."""
    for tag in re.findall(r"<input\b[^>]*>", html, flags=re.IGNORECASE):
        name_match = re.search(r'\bname=["\']onttoken["\']', tag, flags=re.IGNORECASE)
        if not name_match:
            continue
        val_match = re.search(r'\bvalue=["\']([0-9a-fA-F]+)["\']', tag, flags=re.IGNORECASE)
        if val_match:
            return val_match.group(1)
    return None


def fetch_csrf_token(opener: urllib.request.OpenerDirector, base: str, page_path: str) -> str:
    """Fetch a fresh CSRF token from page_path or fall back to GetRandToken.asp."""
    try:
        req = urllib.request.Request(f"{base}{page_path}", method="GET")
        req.add_header("Referer", f"{base}/index.asp")
        with opener.open(req, timeout=10) as resp:
            token = extract_onttoken(resp.read().decode("utf-8", errors="ignore"))
        if token:
            return token
    except Exception:
        pass

    req = urllib.request.Request(f"{base}{CSRF_TOKEN_PATH}", method="POST", data=b"")
    req.add_header("Referer", f"{base}/index.asp")
    with opener.open(req, timeout=10) as resp:
        token = strip_token(resp.read())
    if token and re.fullmatch(r"[0-9a-fA-F]+", token):
        return token
    raise RuntimeError(f"Could not obtain CSRF token from {page_path} or {CSRF_TOKEN_PATH}")


def logout(opener: urllib.request.OpenerDirector, base: str) -> bool:
    """Best-effort logout to release the router's single web-admin session."""
    try:
        req = urllib.request.Request(f"{base}{CSRF_TOKEN_PATH}", method="POST", data=b"")
        req.add_header("Referer", f"{base}/index.asp")
        with opener.open(req, timeout=4) as resp:
            token = strip_token(resp.read())
        if not re.fullmatch(r"[0-9a-fA-F]+", token):
            return False
        payload = urllib.parse.urlencode({"x.X_HW_Token": token}).encode("utf-8")
        req = urllib.request.Request(f"{base}{LOGOUT_PATH}", data=payload, method="POST")
        req.add_header("Referer", f"{base}/index.asp")
        with opener.open(req, timeout=4) as resp:
            resp.read()
            return 200 <= int(getattr(resp, "status", 0)) < 400
    except Exception:
        return False


def fetch_router_device_info(
    base: str,
    username: str,
    password: str,
    current_ip: str | None = None,
) -> dict[str, object]:
    """Best-effort read-only home info fetch (device uptime + WAN session uptime)."""
    opener, cj = build_opener()
    try:
        login(opener, cj, base, username, password)
        try:
            info = dict(verify_router_model(opener, base))
            try:
                wan_html = fetch_router_page(
                    opener, base, WAN_DYNAMIC_INFO, referer=WAN_PAGE
                )
                ip_uptime_s, session_ip = pppoe_session_info(
                    parse_wan_dynamic(wan_html), current_ip
                )
                if ip_uptime_s is not None:
                    info["ip_uptime_s"] = ip_uptime_s
                    info["ip_session_for_ip"] = current_ip or session_ip
            except Exception as exc:
                logger.debug("Could not fetch WAN session uptime: %s", exc)
            return info
        finally:
            logout(opener, base)
    finally:
        close_router_connections(opener)


def get_reboot_target(
    opener: urllib.request.OpenerDirector,
    base: str,
) -> tuple[str, str, str]:
    """Return (page_path, reboot_cgi_path, onttoken), trying reset.asp then firmware.asp."""
    last_error = None
    for page_path, reboot_path in REBOOT_TARGETS:
        try:
            req = urllib.request.Request(f"{base}{page_path}", method="GET")
            req.add_header("Referer", f"{base}/index.asp")
            with opener.open(req, timeout=10) as resp:
                html = resp.read().decode("utf-8", errors="ignore")
            token = extract_onttoken(html)
            if token:
                return page_path, reboot_path, token
            last_error = f"onttoken not found on {page_path}"
        except urllib.error.HTTPError as exc:
            last_error = f"{page_path} returned HTTP {exc.code}"
        except urllib.error.URLError as exc:
            last_error = f"{page_path} failed: {exc.reason}"

    try:
        token = fetch_csrf_token(opener, base, REBOOT_TARGETS[0][0])
        return REBOOT_TARGETS[0][0], REBOOT_TARGETS[0][1], token
    except Exception as exc:
        raise RuntimeError(f"Could not obtain reboot CSRF token ({last_error}; {exc})") from exc


def discover_pppoe_wan(
    opener: urllib.request.OpenerDirector,
    base: str,
    override: str | None = None,
) -> str:
    """Find the active WANPPPConnection domain from wan_dynamicinfo.asp.

    An explicit --wan-domain override is validated by argparse and used as-is.
    """
    if override:
        logger.info("Using explicit WAN domain: %s", override)
        return override

    req = urllib.request.Request(f"{base}{WAN_DYNAMIC_INFO}", method="GET")
    req.add_header("Referer", f"{base}{WAN_PAGE}")
    with opener.open(req, timeout=10) as resp:
        body = resp.read(2_000_000).decode("utf-8", errors="ignore")

    candidates: list[tuple[str, str]] = []
    for domain, status in re.findall(
        r'new\s+WanPPPDynamic\("([^"]*WANPPPConnection\.\d+)"\s*,\s*"([^"]*)"',
        body,
    ):
        if all(domain != existing for existing, _ in candidates):
            candidates.append((domain, status))
    for domain in re.findall(
        r'(InternetGatewayDevice\.WANDevice\.\d+\.WANConnectionDevice\.\d+\.WANPPPConnection\.\d+)',
        body,
    ):
        if all(domain != existing for existing, _ in candidates):
            candidates.append((domain, "unknown"))

    if not candidates:
        raise RuntimeError("No WANPPPConnection found on router; use --mode reboot instead.")

    for domain, status in candidates:
        logger.info("WAN candidate: %s (status: %s)", domain, status)

    connected = [domain for domain, status in candidates if status == "Connected"]
    if connected:
        if len(connected) > 1:
            logger.warning(
                "Multiple Connected WANPPPConnection instances found (%s); using %s. "
                "Select explicitly with --wan-domain.",
                ", ".join(connected),
                connected[0],
            )
        return connected[0]

    logger.warning(
        "No Connected WANPPPConnection found; falling back to %s. Select explicitly with --wan-domain.",
        candidates[0][0],
    )
    return candidates[0][0]


def set_wan_enable(
    opener: urllib.request.OpenerDirector,
    base: str,
    wan_domain: str,
    enabled: bool,
) -> None:
    token = fetch_csrf_token(opener, base, WAN_PAGE)
    url = f"{base}/html/bbsp/wan/set.cgi?y={wan_domain}&RequestFile=html/bbsp/wan/wan.asp"
    payload = urllib.parse.urlencode(
        {"y.Enable": "1" if enabled else "0", "x.X_HW_Token": token}
    ).encode("utf-8")
    req = urllib.request.Request(url, data=payload, method="POST")
    req.add_header("Referer", f"{base}{WAN_PAGE}")
    try:
        with opener.open(req, timeout=15) as resp:
            resp.read()
            if resp.status >= 400:
                raise RuntimeError(f"WAN toggle returned HTTP {resp.status}")
    except urllib.error.HTTPError as exc:
        raise RuntimeError(f"WAN toggle rejected: HTTP {exc.code} {exc.reason}") from exc


def re_enable_wan(
    opener: urllib.request.OpenerDirector,
    cj: http.cookiejar.CookieJar,
    base: str,
    username: str,
    password: str,
    wan_domain: str,
) -> None:
    """Re-enable the WAN interface with retries and session recovery.

    Raises RuntimeError with manual recovery guidance if every attempt fails.
    """
    delays = (1.0, 2.0, 4.0)
    last_exc: Exception | None = None
    for attempt in range(1, len(delays) + 2):
        try:
            set_wan_enable(opener, base, wan_domain, enabled=True)
            if attempt > 1:
                logger.info("WAN %s re-enabled on attempt %d.", wan_domain, attempt)
            return
        except Exception as exc:
            last_exc = exc
            logger.error(
                "Failed to re-enable WAN %s (attempt %d/%d): %s",
                wan_domain,
                attempt,
                len(delays) + 1,
                exc,
            )
        if attempt <= len(delays):
            time.sleep(delays[attempt - 1])
            try:
                logger.info("Re-authenticating before retrying WAN re-enable...")
                login(opener, cj, base, username, password)
            except Exception as login_exc:
                logger.error("Re-login failed while recovering WAN: %s", login_exc)
                if isinstance(login_exc, LoginFailedError):
                    raise RuntimeError(
                        f"CRITICAL: WAN {wan_domain} could not be re-enabled and re-login "
                        f"failed; stopping to avoid locking the router account ({login_exc}). "
                        "Re-enable it manually in the router UI."
                    ) from login_exc
    raise RuntimeError(
        f"CRITICAL: WAN {wan_domain} could not be re-enabled after retries "
        f"(last error: {last_exc}). Re-enable it manually in the router UI."
    )


def reconnect_wan(
    opener: urllib.request.OpenerDirector,
    cj: http.cookiejar.CookieJar,
    base: str,
    username: str,
    password: str,
    wan_domain: str,
) -> None:
    """Cycle PPPoE Enable=0 -> wait 2s -> Enable=1 (always re-enables in finally).

    A failed disable is only fatal if the final re-enable also fails; when the
    WAN is successfully re-enabled the recovered state is reported and the
    caller continues normally.
    """
    logger.info("Disabling WAN %s...", wan_domain)
    disable_error: Exception | None = None
    try:
        set_wan_enable(opener, base, wan_domain, enabled=False)
        time.sleep(2)
    except Exception as exc:
        disable_error = exc
    finally:
        logger.info("Re-enabling WAN %s...", wan_domain)
        try:
            re_enable_wan(opener, cj, base, username, password, wan_domain)
        except Exception as recover_exc:
            logger.critical("%s", recover_exc)
            if disable_error is not None:
                raise RuntimeError(
                    f"{recover_exc} (initial disable error: {disable_error})"
                ) from disable_error
            raise
    if disable_error is not None:
        logger.warning(
            "Initial WAN %s disable failed (%s); re-enable succeeded, continuing.",
            wan_domain,
            disable_error,
        )


def trigger_reboot(
    opener: urllib.request.OpenerDirector,
    base: str,
    page_path: str,
    reboot_path: str,
    onttoken: str,
) -> None:
    payload = urllib.parse.urlencode({"x.X_HW_Token": onttoken}).encode("utf-8")
    req = urllib.request.Request(f"{base}{reboot_path}", data=payload, method="POST")
    req.add_header("Referer", f"{base}{page_path}")
    try:
        with opener.open(req, timeout=15) as resp:
            resp.read()
            if resp.status >= 400:
                raise RuntimeError(f"Reboot endpoint returned HTTP {resp.status}")
    except urllib.error.HTTPError as exc:
        raise RuntimeError(f"Reboot rejected by router: HTTP {exc.code} {exc.reason}") from exc
    except (ConnectionResetError, TimeoutError, urllib.error.URLError):
        # Expected if the router drops the socket immediately while restarting.
        pass


def session_still_valid(opener: urllib.request.OpenerDirector, base: str) -> bool:
    """Check whether index.asp still looks like an authenticated page.

    A 200 response is not enough: after a reboot the router may return its login
    page with HTTP 200. Redirects to a login path and login-page markers are
    treated as an invalidated session.
    """
    try:
        with opener.open(f"{base}/index.asp", timeout=4) as resp:
            status = resp.status
            final_url = resp.geturl()
            body = resp.read(65536).decode("utf-8", errors="ignore")
    except Exception:
        return False
    if status != 200:
        return False
    parsed = urllib.parse.urlparse(final_url)
    if parsed.path in ("", "/") or "login.cgi" in final_url.lower():
        return False
    lowered = body.lower()
    if "login.cgi" in lowered or 'name="username"' in lowered or "name='username'" in lowered:
        return False
    if "errloginlocknum" in lowered or "logintimes" in lowered:
        return False
    return True


def wait_for_router_down(
    opener: urllib.request.OpenerDirector,
    base: str,
    deadline: float,
) -> bool:
    """Confirm the router actually went unreachable or invalidated our session."""
    down_deadline = min(deadline, time.time() + 45)
    while time.time() < down_deadline:
        if not session_still_valid(opener, base):
            logger.info("Router restart confirmed (unreachable / session invalidated).")
            return True
        time.sleep(2)
    return False


def run_once(
    base: str,
    username: str,
    password: str,
    mode: str,
    dry_run: bool,
    no_wait: bool,
    timeout: int,
    old_ip: str | None,
    avoid_ips: set[str] | None = None,
    exclude_filters: tuple[tuple[str, object], ...] = (),
    wan_domain: str | None = None,
) -> tuple[bool, str | None, float]:
    """Execute one rotation attempt. Returns (ip_changed_or_ok, new_ip, elapsed_s)."""
    t0 = time.monotonic()
    deadline = time.time() + timeout
    restart_confirmed = True
    opener, cj = build_opener()

    logger.info("Logging in to %s as %s...", base, username)
    try:
        login(opener, cj, base, username, password)
    except BaseException:
        close_router_connections(opener)
        raise
    logger.info("Login successful.")

    try:
        device = verify_router_model(opener, base)
        logger.info(
            "Router model verified: %s (%s).",
            device.get("model"),
            device.get("software") or "software unknown",
        )
        if mode == "wan":
            wan_domain = discover_pppoe_wan(opener, base, wan_domain)
            token = fetch_csrf_token(opener, base, WAN_PAGE)
            logger.info("Target WAN: %s (CSRF token: %d chars).", wan_domain, len(token))

            if dry_run:
                logger.info(
                    "[DRY RUN] Would toggle y.Enable=0 then y.Enable=1 on %s/html/bbsp/wan/set.cgi?y=%s&RequestFile=html/bbsp/wan/wan.asp",
                    base,
                    wan_domain,
                )
                return True, None, time.monotonic() - t0

            reconnect_wan(opener, cj, base, username, password, wan_domain)
            if no_wait:
                return True, None, time.monotonic() - t0

            close_router_connections(opener)
            logger.info("Waiting for new public IP (timeout: %ss)...", timeout)
            time.sleep(2)
            result = wait_for_public_ip(deadline, poll_interval=2.0)
        else:
            page_path, reboot_path, onttoken = get_reboot_target(opener, base)
            logger.info("Using %s (CSRF token: %d chars).", page_path, len(onttoken))

            if dry_run:
                logger.info("[DRY RUN] Would POST to: %s%s", base, reboot_path)
                return True, None, time.monotonic() - t0

            logger.info("Sending reboot command...")
            trigger_reboot(opener, base, page_path, reboot_path, onttoken)
            logger.info("Reboot command sent.")

            if no_wait:
                return True, None, time.monotonic() - t0

            close_router_connections(opener)
            if not wait_for_router_down(opener, base, deadline):
                restart_confirmed = False
                logger.warning(
                    "Could not confirm router restart (it still responded); polling public IP until deadline anyway."
                )

            logger.info("Waiting for internet & new public IP (remaining: %ds)...", max(0, int(deadline - time.time())))
            result = wait_for_public_ip(deadline, poll_interval=2.5)

        elapsed = time.monotonic() - t0
        if not result:
            logger.error("Timed out waiting for public IP within %ss.", timeout)
            return False, None, elapsed

        new_ip, source = result
        if ip_is_excluded(new_ip, exclude_filters):
            logger.warning("Got excluded IP (%s); not accepting it.", new_ip)
            return False, new_ip, elapsed
        if old_ip and new_ip == old_ip:
            logger.warning("Public IP did not change (ISP assigned the same IP: %s).", new_ip)
            return False, new_ip, elapsed
        if avoid_ips and new_ip in avoid_ips:
            logger.warning("Got a recently used IP (%s).", new_ip)
            return False, new_ip, elapsed
        if not restart_confirmed and not old_ip:
            logger.warning(
                "Restart was not confirmed and no baseline public IP was available; not reporting success."
            )
            return False, new_ip, elapsed

        logger.info("Old IP: %s | New IP: %s (via %s, %.1fs)", old_ip or "unknown", new_ip, source, elapsed)
        append_ip_history(old_ip, new_ip, mode, elapsed)
        if not old_ip:
            return True, new_ip, elapsed
        logger.info("Public IP changed successfully!")
        return True, new_ip, elapsed
    finally:
        try:
            # Reboot resets the session itself; avoid delaying --no-wait while it restarts.
            if dry_run or mode == "wan":
                logout(opener, base)
        finally:
            close_router_connections(opener)


def run_attempts(
    *,
    base: str,
    username: str,
    password: str,
    mode: str,
    dry_run: bool,
    no_wait: bool,
    timeout: int,
    old_ip: str | None,
    retries: int,
    history_size: int,
    exclude_filters: tuple[tuple[str, object], ...],
    wan_domain: str | None = None,
    run_once_func=run_once,
) -> tuple[bool, str | None, float]:
    """Run one or more rotation attempts.

    old_ip stays the last confirmed/accepted baseline across failed attempts.
    Rejected candidate IPs are added to avoid_ips only; they never become the
    comparison baseline. Recent IPs from history are avoided regardless of
    whether retries are enabled.
    """
    avoid_ips = set(load_recent_ips(history_size))
    if old_ip:
        avoid_ips.add(old_ip)
    attempts = 1 + max(0, retries)
    changed = False
    new_ip: str | None = None
    elapsed = 0.0
    for attempt in range(1, attempts + 1):
        if attempts > 1:
            logger.info("Attempt %d/%d (mode: %s)...", attempt, attempts, mode)
        changed, new_ip, elapsed = run_once_func(
            base=base,
            username=username,
            password=password,
            mode=mode,
            dry_run=dry_run,
            no_wait=no_wait,
            timeout=timeout,
            old_ip=old_ip,
            avoid_ips=avoid_ips,
            exclude_filters=exclude_filters,
            wan_domain=wan_domain,
        )
        if changed:
            return True, new_ip, elapsed
        if new_ip is not None:
            avoid_ips.add(new_ip)
    return changed, new_ip, elapsed


def positive_int(raw: str) -> int:
    try:
        value = int(raw)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("expected a positive integer") from exc
    if value <= 0:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return value


def nonnegative_int(raw: str) -> int:
    try:
        value = int(raw)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("expected a non-negative integer") from exc
    if value < 0:
        raise argparse.ArgumentTypeError("expected a non-negative integer")
    return value


def router_base_url(raw: str) -> str:
    value = raw.strip()
    parsed = urllib.parse.urlparse(value)
    if parsed.scheme.lower() != "https":
        raise argparse.ArgumentTypeError(
            "--host must use https:// (router credentials are never sent over plain HTTP)"
        )
    if parsed.username or parsed.password:
        raise argparse.ArgumentTypeError("--host must not include credentials")
    if not parsed.hostname:
        raise argparse.ArgumentTypeError("--host must include a hostname or IP address")
    if parsed.path not in ("", "/") or parsed.params or parsed.query or parsed.fragment:
        raise argparse.ArgumentTypeError(
            "--host must be a base URL like https://192.168.100.1 (no path/query/fragment)"
        )
    try:
        port = parsed.port
    except ValueError as exc:
        raise argparse.ArgumentTypeError("--host has an invalid port") from exc
    host = parsed.hostname
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?", host):
            raise argparse.ArgumentTypeError(f"--host has an invalid hostname: {host!r}")
    netloc = f"[{host}]" if ":" in host else host
    if port is not None:
        netloc = f"{netloc}:{port}"
    return f"https://{netloc}"


def wan_domain_arg(raw: str) -> str:
    value = raw.strip()
    if not WAN_DOMAIN_RE.fullmatch(value):
        raise argparse.ArgumentTypeError(
            "expected a WANPPPConnection domain like "
            "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1"
        )
    return value


def ca_cert_arg(raw: str) -> pathlib.Path:
    path = pathlib.Path(raw).expanduser()
    if not path.is_file():
        raise argparse.ArgumentTypeError(f"CA certificate file not found: {path}")
    return path


def read_key(prompt: str, *, skip_whitespace: bool = False) -> str:
    """Read one key immediately on a TTY without waiting for Enter."""
    sys.stdout.write(prompt)
    sys.stdout.flush()
    if not sys.stdin.isatty():
        while True:
            line = sys.stdin.readline()
            if line == "":
                raise EOFError
            stripped = line.strip()
            if skip_whitespace and not stripped:
                continue
            return stripped[:1].lower()
    fd = sys.stdin.fileno()
    old_attrs = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd, termios.TCSANOW)
        while True:
            char = sys.stdin.read(1)
            if char == "":
                raise EOFError
            if skip_whitespace and char in "\r\n\t ":
                continue
            break
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
    sys.stdout.write(char + "\n")
    sys.stdout.flush()
    return char.lower()


def confirm_action(prompt: str) -> bool:
    try:
        answer = read_key(f"{prompt} [y/N]: ")
    except (EOFError, KeyboardInterrupt):
        print()
        return False
    return answer in ("y", "yes")


def clear_screen() -> None:
    """Clear the visible terminal; no-op when stdout is not a TTY."""
    if not sys.stdout.isatty():
        return
    sys.stdout.write("\033[H\033[2J")
    sys.stdout.flush()


def wait_for_enter(prompt: str = "  Press Enter to return home...") -> None:
    """Pause after a menu command until the user presses Enter."""
    sys.stdout.write(color(prompt, "2"))
    sys.stdout.flush()
    sys.stdin.readline()


ARROW_KEY_NAMES = {"A": "up", "B": "down", "C": "right", "D": "left"}


def _read_tty_char(fd: int, timeout: float | None = None) -> str:
    if timeout is not None:
        try:
            ready, _, _ = select.select([fd], [], [], timeout)
        except (OSError, ValueError):
            return ""
        if not ready:
            return ""
    try:
        data = os.read(fd, 1)
    except OSError:
        return ""
    if not data:
        return ""
    return data.decode("utf-8", errors="replace")


def _decode_menu_escape(read_next) -> str:
    second = read_next(0.05)
    if second == "[":
        third = read_next(0.05)
        while third and not ("@" <= third <= "~"):
            third = read_next(0.05)
        return ARROW_KEY_NAMES.get(third, "escape")
    if second == "O":
        third = read_next(0.05)
        return ARROW_KEY_NAMES.get(third, "escape")
    return "escape"


def read_menu_key() -> str:
    """Read a menu key without echo: named arrow/enter/escape or a character."""
    if not sys.stdin.isatty():
        line = sys.stdin.readline()
        if line == "":
            raise EOFError
        stripped = line.strip().lower()
        if not stripped:
            return "enter"
        return stripped[:1]
    fd = sys.stdin.fileno()
    old_attrs = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd, termios.TCSANOW)
        char = _read_tty_char(fd)
        if char == "":
            raise EOFError
        if char in "\r\n":
            return "enter"
        if char == "\x1b":
            return _decode_menu_escape(
                lambda timeout: _read_tty_char(fd, timeout)
            )
        if char == "\x7f" or char == "\x08":
            return "backspace"
        if char == "\t":
            return "tab"
        return char.lower()
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)


class ElapsedTicker:
    """Single-line live elapsed clock for long interactive actions."""

    def __init__(self, interval: float = 0.5) -> None:
        self.interval = interval
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._started = 0.0
        self._wrote = False

    def start(self) -> None:
        if not sys.stdout.isatty():
            return
        self._started = time.monotonic()
        self._thread = threading.Thread(
            target=self._run, name="router-elapsed", daemon=True
        )
        self._thread.start()

    def _run(self) -> None:
        while not self._stop.wait(self.interval):
            elapsed = time.monotonic() - self._started
            self._wrote = True
            sys.stdout.write(
                f"\r\033[2K  Elapsed {format_elapsed_clock(elapsed)}"
            )
            sys.stdout.flush()

    def stop(self) -> None:
        self._stop.set()
        thread = self._thread
        if thread is not None:
            thread.join(timeout=1.0)
            if self._wrote and sys.stdout.isatty():
                sys.stdout.write("\r\033[2K")
                sys.stdout.flush()
        self._thread = None


MENU_PROMPT = "  Select [1-6, 0] › "

MENU_ACTIONS = {
    "1": "wan",
    "2": "reboot",
    "3": "status",
    "4": "ip",
    "5": "devices",
    "6": "access",
    "0": "exit",
}

MENU_LABELS = {
    "1": "WAN reconnect",
    "2": "Reboot",
    "3": "Status / dry run",
    "4": "IP / history",
    "5": "Devices",
    "6": "Wi-Fi",
    "0": "Exit",
}

MENU_SECTIONS = (
    ("Rotate", ("1", "2")),
    ("Inspect", ("3", "4")),
    ("Manage", ("5", "6")),
    ("Exit", ("0",)),
)
MENU_ORDER = tuple(key for _, keys in MENU_SECTIONS for key in keys)

MENU_VIEW_LABELS = {
    "history": "IP history",
    "status": "router status",
    "devices": "connected devices",
    "wifi": "Wi-Fi status",
}


def menu_action_timing(key: str, durations: dict[str, float] | None) -> str:
    action = MENU_ACTIONS.get(key)
    if action not in ("wan", "reboot"):
        return ""
    value = durations.get(action) if isinstance(durations, dict) else None
    if isinstance(value, (int, float)):
        return format_duration(float(value))
    return "~15-25s" if action == "wan" else "~60-120s"


def format_menu_lines(
    selected: str | None = None,
    durations: dict[str, float] | None = None,
) -> list[str]:
    """Render the compact grouped menu with optional cursor highlight/timings."""
    lines: list[str] = []
    for section, keys in MENU_SECTIONS:
        items = []
        for key in keys:
            label = MENU_LABELS[key]
            timing = menu_action_timing(key, durations)
            text = f"{key} {label}"
            if selected == key:
                if timing:
                    text += f" · {timing}"
                items.append(color(f"› {text}", "1;36"))
            else:
                suffix = color(f" · {timing}", "2") if timing else ""
                items.append(f"  {color(key, '1;36')} {label}{suffix}")
        choices = "  ".join(items)
        lines.append(f"  {color(f'{section:<8}', '2')}  {choices}")
    return lines


def format_menu_hint(message: str | None = None) -> str:
    if message:
        safe_message = sanitize_display_text(message)
        if safe_message:
            return color(f"  {safe_message}", "31")
    return color("  ↑↓/←→ move · Enter run · 1-6/0 quick select", "2")


def release_lock(lock_handle) -> None:
    if lock_handle is None:
        return
    try:
        fcntl.flock(lock_handle.fileno(), fcntl.LOCK_UN)
        lock_handle.close()
    except Exception:
        pass


def run_menu_view(
    view: str,
    base: str,
    username: str,
    password: str,
    *,
    current_ip: str | None = None,
) -> dict[str, object] | None:
    if view == "history":
        show_ip_history(10, current_ip=current_ip)
        return None
    if view == "status":
        return show_router_status(base, username, password)
    if view == "devices":
        return show_connected_devices(base, username, password)
    if view == "wifi":
        return show_wifi_status(base, username, password)
    return None


def run_interactive_menu(
    *,
    base: str,
    username: str,
    password: str,
    timeout: int,
    retries: int,
    history_size: int,
    exclude_filters: tuple[tuple[str, object], ...],
    wan_domain: str | None,
    old_ip: str | None,
    device_info: dict[str, object] | None = None,
) -> int:
    ip_checked_at = time.strftime("%H:%M:%S") if old_ip else None
    if isinstance(device_info, dict):
        device_info = {**device_info, "fetched_at": time.time()}
    last_durations = last_action_durations()

    def draw_home(
        selected: str | None,
        message: str | None,
        *,
        redraw: bool,
    ) -> None:
        header = format_home_header(old_ip, device_info)
        lines = [
            "",
            color(f"  {header}", "1;36"),
            "",
        ]
        lines.extend(format_menu_lines(selected, last_durations))
        lines.append(format_menu_hint(message))
        if redraw and sys.stdout.isatty():
            sys.stdout.write(f"\033[{len(lines)}A\r\033[J")
        sys.stdout.write("\n".join(lines) + "\n")
        sys.stdout.write(color(MENU_PROMPT, "1;36"))
        sys.stdout.flush()

    try:
        while True:
            selected: str | None = MENU_ORDER[0]
            message: str | None = None
            draw_home(selected, message, redraw=False)
            while True:
                try:
                    event = read_menu_key()
                except (EOFError, KeyboardInterrupt):
                    print()
                    logger.info("Exited by user.")
                    return 0
                if event in ("up", "left", "down", "right"):
                    if selected is None:
                        selected = MENU_ORDER[0]
                    else:
                        index = MENU_ORDER.index(selected)
                        step = -1 if event in ("up", "left") else 1
                        selected = MENU_ORDER[
                            (index + step) % len(MENU_ORDER)
                        ]
                    message = None
                    draw_home(selected, message, redraw=True)
                    continue
                if event == "escape":
                    selected = None
                    message = None
                    draw_home(selected, message, redraw=True)
                    continue
                if event == "enter":
                    if selected is None:
                        message = (
                            "Use arrows to highlight an option, then Enter — "
                            "or type 1-6/0"
                        )
                        draw_home(selected, message, redraw=True)
                        continue
                    choice = selected
                    break
                if event in ("tab", "backspace") or event.isspace():
                    continue
                if len(event) == 1 and event in MENU_ACTIONS:
                    choice = event
                    break
                message = f"Invalid choice: {event} (use 1-6/0, or arrows + Enter)"
                logger.error(
                    "Invalid choice: %s (enter a number 1-6, or 0 to exit)",
                    event,
                )
                draw_home(selected, message, redraw=True)
            action = MENU_ACTIONS[choice]
            sys.stdout.write(color(choice, "1;36") + "\n")
            sys.stdout.flush()
            if action == "exit":
                logger.info("Exited by user.")
                return 0
            if action == "wan":
                print()
                print("WAN reconnect will briefly drop the internet connection (~5-15s).")
                if not confirm_action("Reconnect WAN now?"):
                    clear_screen()
                    continue
            if action == "reboot":
                print()
                print("Full router reboot will drop Wi-Fi/LAN for ~60-120s.")
                if not confirm_action("Reboot the router now?"):
                    clear_screen()
                    continue

            if action in ("wan", "reboot", "dry-run"):
                run_mode = "reboot" if action == "reboot" else "wan"
                run_dry = action == "dry-run"
                if run_dry:
                    print("  Running dry-run login/token check...", flush=True)
                elif action == "wan":
                    print(
                        f"  Reconnecting WAN; waiting up to {timeout}s for a new public IP...",
                        flush=True,
                    )
                else:
                    print(
                        f"  Rebooting router; waiting up to {timeout}s for it to return...",
                        flush=True,
                    )
                action_lock = None
                action_started = time.perf_counter()
                ticker = ElapsedTicker()
                try:
                    if not run_dry:
                        action_lock = acquire_lock()
                    ticker.start()
                    changed, new_ip, elapsed = run_attempts(
                        base=base,
                        username=username,
                        password=password,
                        mode=run_mode,
                        dry_run=run_dry,
                        no_wait=False,
                        timeout=timeout,
                        old_ip=old_ip,
                        retries=retries,
                        history_size=history_size,
                        exclude_filters=exclude_filters,
                        wan_domain=wan_domain,
                    )
                    ticker.stop()
                    if action in ("wan", "reboot"):
                        last_durations[run_mode] = elapsed

                    print()
                    if run_dry:
                        print(color("================================", "36"))
                        print(color("  DRY RUN COMPLETE (no changes)", "1;36"))
                        print(f"  Current IP : {sanitize_display_text(old_ip) or 'unknown'}")
                        print(f"  Elapsed    : {format_duration(elapsed)}")
                        print(color("================================", "36"))
                    elif changed and new_ip and old_ip and new_ip != old_ip:
                        ping_res = check_latency_ms()
                        print(color("================================", "32"))
                        print(color("  SUCCESS! Public IP Changed", "1;32"))
                        print(f"  Old IP  : {sanitize_display_text(old_ip)}")
                        print(
                            color(
                                f"  New IP  : {sanitize_display_text(new_ip)}",
                                "1;32",
                            )
                        )
                        if ping_res:
                            print(
                                f"  Latency : {ping_res[1]:.1f} ms "
                                f"({sanitize_display_text(ping_res[0])})"
                            )
                        print(f"  Elapsed : {format_duration(elapsed)}")
                        print(color("================================", "32"))
                        notify(
                            "Router IP Changed",
                            f"{sanitize_display_text(old_ip)} -> "
                            f"{sanitize_display_text(new_ip)} ({format_duration(elapsed)})",
                        )
                        old_ip = new_ip
                        ip_checked_at = time.strftime("%H:%M:%S")
                    elif changed and new_ip:
                        ping_res = check_latency_ms()
                        print(color("================================", "32"))
                        print(color("  SUCCESS! Router is back online", "1;32"))
                        print(
                            color(
                                f"  New IP  : {sanitize_display_text(new_ip)}",
                                "1;32",
                            )
                        )
                        if ping_res:
                            print(
                                f"  Latency : {ping_res[1]:.1f} ms "
                                f"({sanitize_display_text(ping_res[0])})"
                            )
                        print(f"  Elapsed : {format_duration(elapsed)}")
                        print(color("================================", "32"))
                        notify(
                            "Router Back Online",
                            f"IP: {sanitize_display_text(new_ip)} "
                            f"({format_duration(elapsed)})",
                        )
                        old_ip = new_ip
                        ip_checked_at = time.strftime("%H:%M:%S")
                    else:
                        if new_ip is None:
                            print(color("================================", "31"))
                            print(color("  FAILED (no new IP returned; check log)", "1;31"))
                            print(
                                f"  Old IP  : {sanitize_display_text(old_ip) or 'unknown'}"
                            )
                            print(f"  Elapsed : {format_duration(elapsed)}")
                            print(color("================================", "31"))
                        else:
                            print(color("================================", "33"))
                            print(color("  DONE (IP did NOT change)", "1;33"))
                            print(
                                f"  Old IP  : {sanitize_display_text(old_ip) or 'unknown'}"
                            )
                            print(
                                f"  New IP  : {sanitize_display_text(new_ip) or 'unknown'}"
                            )
                            print(f"  Elapsed : {format_duration(elapsed)}")
                            print(color("================================", "33"))

                    if action == "reboot" and not run_dry:
                        if changed:
                            try:
                                refreshed = fetch_router_device_info(
                                    base, username, password, current_ip=old_ip
                                )
                                device_info = {**refreshed, "fetched_at": time.time()}
                            except Exception as refresh_exc:
                                logger.warning(
                                    "Could not refresh router uptime: %s", refresh_exc
                                )
                                device_info = None
                        else:
                            device_info = None
                except Exception as exc:
                    ticker.stop()
                    logger.error("Failed: %s", exc)
                    print()
                    print(color("================================", "31"))
                    print(color(f"  FAILED: {sanitize_display_text(exc)}", "1;31"))
                    print(color("================================", "31"))
                finally:
                    ticker.stop()
                    release_lock(action_lock)
                action_elapsed = time.perf_counter() - action_started
                print(color(f"  Done in {format_duration(action_elapsed)}", "2"))
                wait_for_enter()
                clear_screen()
                continue

            if action == "ip":
                action_started = time.perf_counter()
                print("  Checking public IP and latency...", flush=True)
                try:
                    old_ip, source = get_public_ip()
                    ip_checked_at = time.strftime("%H:%M:%S")
                    ping_res = check_latency_ms()
                    extra = f" | ping {ping_res[0]}: {ping_res[1]:.1f} ms" if ping_res else ""
                    changed_text, age_text = ip_session_display(old_ip, device_info)
                    uptime_text, _ = format_device_uptime(device_info)
                    print()
                    print(color("================================", "36"))
                    print(color("  Current Public IP", "1;36"))
                    print(f"  Public IP : {sanitize_display_text(old_ip)}")
                    print(f"  Source    : {sanitize_display_text(source)}")
                    if ping_res:
                        print(
                            f"  Latency   : {ping_res[1]:.1f} ms "
                            f"({sanitize_display_text(ping_res[0])})"
                        )
                    print(f"  Checked   : {ip_checked_at}")
                    print(f"  Last change: {changed_text}")
                    print(f"  Time on IP: {age_text}")
                    if uptime_text != "unavailable":
                        print(f"  Router uptime: {uptime_text}")
                    print(color("================================", "36"))
                    logger.info("Checked public IP (%s): %s%s", source, old_ip, extra)
                except Exception as exc:
                    logger.warning("Could not check public IP: %s", exc)
                    print(
                        color(
                            f"  Could not check public IP: {sanitize_display_text(exc)}",
                            "31",
                        )
                    )
                show_ip_history(10, current_ip=old_ip)
                action_elapsed = time.perf_counter() - action_started
                print(color(f"  Done in {format_duration(action_elapsed)}", "2"))
                wait_for_enter()
                clear_screen()
                continue

            if action == "access":
                action_started = time.perf_counter()
                try:
                    run_management_menu(base, username, password)
                except Exception as exc:
                    logger.error("Could not manage Wi-Fi access: %s", exc)
                    print()
                    print(color("================================", "31"))
                    print(
                        color(
                            f"  FAILED: {sanitize_display_text(exc)}", "1;31"
                        )
                    )
                    print(color("================================", "31"))
                action_elapsed = time.perf_counter() - action_started
                print(color(f"  Done in {format_duration(action_elapsed)}", "2"))
                wait_for_enter()
                clear_screen()
                continue

            if action in MENU_VIEW_LABELS:
                action_started = time.perf_counter()
                if action != "history":
                    print(f"  Fetching {MENU_VIEW_LABELS[action]}...", flush=True)
                view_failed = False
                try:
                    view_result = run_menu_view(
                        action, base, username, password, current_ip=old_ip
                    )
                    if isinstance(view_result, dict):
                        device_data = view_result.get("device")
                        if isinstance(device_data, dict) and device_data.get("uptime"):
                            device_info = {**device_data, "fetched_at": time.time()}
                            ip_uptime_s, session_ip = pppoe_session_info(
                                view_result.get("wan"), old_ip
                            )
                            if ip_uptime_s is not None:
                                device_info["ip_uptime_s"] = ip_uptime_s
                                device_info["ip_session_for_ip"] = old_ip or session_ip
                except Exception as exc:
                    view_failed = True
                    logger.error("Could not load %s: %s", MENU_VIEW_LABELS[action], exc)
                    print()
                    print(color("================================", "31"))
                    print(
                        color(
                            f"  FAILED: {sanitize_display_text(exc)}", "1;31"
                        )
                    )
                    print(color("================================", "31"))
                if action == "status" and not view_failed:
                    print("  Running dry-run login/token check...", flush=True)
                    try:
                        _, _, dry_elapsed = run_attempts(
                            base=base,
                            username=username,
                            password=password,
                            mode="wan",
                            dry_run=True,
                            no_wait=False,
                            timeout=timeout,
                            old_ip=old_ip,
                            retries=retries,
                            history_size=history_size,
                            exclude_filters=exclude_filters,
                            wan_domain=wan_domain,
                        )
                        print()
                        print(color("================================", "36"))
                        print(color("  DRY RUN COMPLETE (no changes)", "1;36"))
                        print(f"  Current IP : {sanitize_display_text(old_ip) or 'unknown'}")
                        print(f"  Elapsed    : {format_duration(dry_elapsed)}")
                        print(color("================================", "36"))
                    except Exception as exc:
                        logger.error("Dry run failed: %s", exc)
                        print(
                            color(
                                f"  DRY RUN FAILED: {sanitize_display_text(exc)}",
                                "31",
                            )
                        )
                action_elapsed = time.perf_counter() - action_started
                print(color(f"  Done in {format_duration(action_elapsed)}", "2"))
                wait_for_enter()
                clear_screen()
                continue
    except KeyboardInterrupt:
        print()
        logger.warning("Interrupted by user.")
        return 130


def main() -> int:
    os.umask(0o077)
    env_values = load_env_file(ENV_FILE)

    parser = argparse.ArgumentParser(
        description="Huawei HG8145V5 router helper: rotate IP, inspect status, manage Wi-Fi access"
    )
    parser.add_argument(
        "--mode",
        choices=("reboot", "wan"),
        default=None,
        help="Rotation mode: 'wan' (fast PPPoE reconnect; default non-interactive) "
        "or 'reboot' (full restart)",
    )
    parser.add_argument(
        "--host",
        type=router_base_url,
        default=DEFAULT_HOST,
        help=f"Router https:// base URL (default: {DEFAULT_HOST}; plain HTTP is refused)",
    )
    parser.add_argument(
        "--user",
        default=resolve_setting(env_values, "ROUTER_USER", DEFAULT_USER),
        help="Admin username (ROUTER_USER env or .env)",
    )
    parser.add_argument(
        "--ca-cert",
        type=ca_cert_arg,
        default=None,
        metavar="PATH",
        help="PEM CA certificate for router HTTPS verification "
        "(default: ROUTER_CA_CERT or ~/.config/home-router-tls/ca.crt if present)",
    )
    view_group = parser.add_mutually_exclusive_group()
    view_group.add_argument(
        "--status",
        action="store_true",
        help="Show detailed router status (read-only; skips lock/state)",
    )
    view_group.add_argument(
        "--devices",
        action="store_true",
        help="List connected LAN/Wi-Fi devices (read-only; skips lock/state)",
    )
    view_group.add_argument(
        "--wifi",
        action="store_true",
        help="Show Wi-Fi radios/clients and security summary (read-only; skips lock/state)",
    )
    view_group.add_argument(
        "--mac-filter",
        action="store_true",
        help="Show Wi-Fi MAC access filter state/rules and devices (read-only; skips lock/state)",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Output --status, --devices, --wifi, or --mac-filter as JSON",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Check IP, login, and inspect target without toggling WAN/reboot or writing local state",
    )
    parser.add_argument("--no-wait", action="store_true", help="Exit immediately after triggering reboot/reconnect")
    parser.add_argument("--timeout", type=positive_int, default=180, help="Total wait deadline in seconds (default: 180)")
    parser.add_argument("--retries", type=nonnegative_int, default=0, help="Extra attempts if ISP assigns the same/recent IP (default: 0)")
    parser.add_argument("--history-size", type=nonnegative_int, default=5, help="Avoid repeating the last N IPs from history (default: 5, 0 to disable)")
    parser.add_argument(
        "--history",
        nargs="?",
        const=10,
        type=positive_int,
        default=None,
        metavar="N",
        help="Show recent IP history (last N entries, default 10) and exit",
    )
    parser.add_argument(
        "--exclude-prefix",
        action="append",
        default=[],
        help="Skip matching IPs (repeatable): an IP, CIDR, or dotted prefix such as 100.64.",
    )
    parser.add_argument(
        "--wan-domain",
        type=wan_domain_arg,
        default=None,
        metavar="DOMAIN",
        help="Explicit WANPPPConnection domain to toggle/query instead of auto-detection",
    )
    parser.add_argument(
        "--log-file",
        default=resolve_setting(env_values, "ROUTER_LOG_FILE", DEFAULT_LOG_FILE),
        help=f"Log file path (default: {DEFAULT_LOG_FILE}, pass '' to disable file logging)",
    )
    args = parser.parse_args()

    readonly_mode = (
        "status"
        if args.status
        else "devices"
        if args.devices
        else "wifi"
        if args.wifi
        else "mac-filter"
        if args.mac_filter
        else None
    )
    if args.json and readonly_mode is None:
        parser.error("--json requires --status, --devices, --wifi, or --mac-filter")
    if readonly_mode is not None:
        if args.history is not None:
            parser.error("--history cannot be combined with read-only view options")
        if args.mode is not None or args.dry_run or args.no_wait:
            parser.error("read-only view options cannot be combined with rotation options")

    if args.history is not None:
        show_ip_history(args.history)
        return 0

    interactive = (
        readonly_mode is None
        and args.mode is None
        and not args.dry_run
        and not args.no_wait
        and sys.stdin.isatty()
    )
    setup_logging(
        "" if (args.dry_run or readonly_mode is not None) else args.log_file,
        stream=sys.stderr if args.json else None,
        console_level=None if interactive else logging.INFO,
    )

    def main_error(message: str) -> None:
        safe_message = sanitize_display_text(message)
        logger.error("%s", message)
        if interactive:
            print(f"Error: {safe_message}", file=sys.stderr)

    global CONFIGURED_CA_CERT
    ca_raw = args.ca_cert or resolve_setting(env_values, "ROUTER_CA_CERT", None)
    if ca_raw:
        try:
            CONFIGURED_CA_CERT = ca_cert_arg(str(ca_raw))
        except argparse.ArgumentTypeError as exc:
            main_error(str(exc))
            return 2
    else:
        CONFIGURED_CA_CERT = None

    base = args.host.rstrip("/")
    username = args.user
    password = resolve_setting(env_values, "ROUTER_PASS", "") or ""
    if not username or username == DEFAULT_USER:
        main_error("Set ROUTER_USER in a private .env (chmod 600), or export ROUTER_USER")
        return 2
    if not password or password == DEFAULT_PASSWORD:
        if sys.stdin.isatty():
            password = getpass.getpass(f"Password for {username}@{base}: ")
        else:
            main_error("Set ROUTER_PASS in a private .env (chmod 600), or export ROUTER_PASS")
            return 2
        if not password:
            main_error("No password provided.")
            return 2

    if readonly_mode is not None:
        try:
            if readonly_mode == "status":
                payload = show_router_status(base, username, password, as_json=args.json)
            elif readonly_mode == "devices":
                payload = show_connected_devices(base, username, password, as_json=args.json)
            elif readonly_mode == "wifi":
                payload = show_wifi_status(base, username, password, as_json=args.json)
            else:
                payload = show_mac_filter_status(base, username, password, as_json=args.json)
            return 1 if payload.get("errors") else 0
        except KeyboardInterrupt:
            print()
            logger.warning("Interrupted by user.")
            return 130
        except Exception as exc:
            logger.error("Failed: %s", exc)
            return 1

    try:
        exclude_filters = parse_exclude_filters(args.exclude_prefix)
    except ValueError as exc:
        main_error(str(exc))
        return 2

    mode = args.mode
    dry_run = args.dry_run

    lock_fh = None
    if not dry_run and not interactive:
        try:
            lock_fh = acquire_lock()
        except Exception as exc:
            logger.error("Failed: %s", exc)
            return 1

    try:
        if interactive:
            old_ip = load_cached_public_ip(args.log_file)
            if old_ip:
                logger.info("Using cached public IP from local history/log: %s", old_ip)
            else:
                logger.info("No cached public IP in local history/log; starting with unknown IP")
            return run_interactive_menu(
                base=base,
                username=username,
                password=password,
                timeout=args.timeout,
                retries=args.retries,
                history_size=args.history_size,
                exclude_filters=exclude_filters,
                wan_domain=args.wan_domain,
                old_ip=old_ip,
                device_info=None,
            )

        old_ip = None
        try:
            old_ip, source = get_public_ip()
            logger.info("Current public IP (%s): %s", source, old_ip)
        except Exception as exc:
            logger.warning("Could not fetch current public IP: %s", exc)

        if mode is None:
            mode = "wan"
        changed, new_ip, elapsed = run_attempts(
            base=base,
            username=username,
            password=password,
            mode=mode,
            dry_run=dry_run,
            no_wait=args.no_wait,
            timeout=args.timeout,
            old_ip=old_ip,
            retries=args.retries,
            history_size=args.history_size,
            exclude_filters=exclude_filters,
            wan_domain=args.wan_domain,
        )
        if changed:
            if new_ip and old_ip and new_ip != old_ip:
                ping_res = check_latency_ms()
                if ping_res:
                    logger.info("Ping %s: %.1f ms", ping_res[0], ping_res[1])
                notify("Router IP Changed", f"{old_ip} -> {new_ip} ({format_duration(elapsed)})")
            return 0
        return 1
    except KeyboardInterrupt:
        print()
        logger.warning("Interrupted by user.")
        return 130
    except Exception as exc:
        main_error(f"Failed: {exc}")
        return 1
    finally:
        release_lock(lock_fh)


if __name__ == "__main__":
    raise SystemExit(main())
