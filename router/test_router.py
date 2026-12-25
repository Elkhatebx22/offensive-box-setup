#!/usr/bin/env python3
"""Unit tests for WE_HG8145V5.py (stdlib unittest; no network/router needed).

Run from the repo root:
  PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover \
      -s router -p 'test_*.py' -v
"""

import argparse
import contextlib
import http.client
import http.server
import importlib.util
import io
import ipaddress
import json
import logging
import os
import pathlib
import re
import stat
import sys
import tempfile
import threading
import time
import types
import unittest
import urllib.error
import urllib.request
from unittest import mock

SCRIPT = pathlib.Path(__file__).resolve().parent / "WE_HG8145V5.py"
SPEC = importlib.util.spec_from_file_location("router_under_test", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
router = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = router
SPEC.loader.exec_module(router)


def write_private(path: pathlib.Path, text: str, mode: int = 0o600) -> None:
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    fd = os.open(path, flags, mode)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fd = -1
            fh.write(text)
    finally:
        if fd >= 0:
            os.close(fd)


class StateDirTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="rotate-ip-test-")
        self.addCleanup(self.tmp.cleanup)
        root = pathlib.Path(self.tmp.name)
        self.state = root / "state"
        self.state.mkdir(mode=0o700)
        self.history = self.state / "ip_history.txt"
        self.lock = self.state / "router.lock"
        self.patch = mock.patch.multiple(
            router,
            STATE_DIR=self.state,
            HISTORY_FILE=self.history,
            LOCK_FILE=self.lock,
        )
        self.patch.start()
        self.addCleanup(self.patch.stop)


class EnvFileTests(StateDirTestCase):
    def test_valid_private_env_is_whitelisted_and_not_exported(self) -> None:
        path = self.state / ".env"
        write_private(
            path,
            "ROUTER_USER=admin\n"
            "ROUTER_PASS='s3cret'\n"
            "# comment\n"
            "ROUTER_LOG_FILE=/tmp/custom.log\n",
        )
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(
                router.load_env_file(path),
                {
                    "ROUTER_USER": "admin",
                    "ROUTER_PASS": "s3cret",
                    "ROUTER_LOG_FILE": "/tmp/custom.log",
                },
            )
            self.assertNotIn("ROUTER_USER", os.environ)
            self.assertNotIn("ROUTER_PASS", os.environ)

    def test_unsupported_key_is_ignored_with_warning(self) -> None:
        path = self.state / ".env"
        write_private(path, "ROUTER_USER=admin\nROUTER_PASS=secret\nPATH=/evil\n")
        with self.assertLogs(router.logger, level="WARNING") as logs:
            values = router.load_env_file(path)
        self.assertEqual(values, {"ROUTER_USER": "admin", "ROUTER_PASS": "secret"})
        self.assertTrue(any("Ignoring unsupported key" in line for line in logs.output))

    def test_group_or_other_readable_env_is_rejected(self) -> None:
        path = self.state / ".env"
        write_private(path, "ROUTER_USER=admin\nROUTER_PASS=secret\n", mode=0o640)
        with self.assertLogs(router.logger, level="WARNING") as logs:
            self.assertEqual(router.load_env_file(path), {})
        self.assertTrue(any("permissions" in line for line in logs.output))
        self.assertNotIn("secret", "\n".join(logs.output))

    def test_symlink_env_is_rejected(self) -> None:
        target = self.state / "real.env"
        write_private(target, "ROUTER_USER=admin\nROUTER_PASS=secret\n")
        link = self.state / ".env"
        os.symlink(target, link)
        with self.assertLogs(router.logger, level="WARNING"):
            self.assertEqual(router.load_env_file(link), {})

    def test_non_regular_env_is_rejected(self) -> None:
        path = self.state / ".env"
        path.mkdir(mode=0o700)
        with self.assertLogs(router.logger, level="WARNING") as logs:
            self.assertEqual(router.load_env_file(path), {})
        self.assertTrue(any("not a regular file" in line for line in logs.output))

    def test_wrong_owner_env_is_rejected(self) -> None:
        path = self.state / ".env"
        write_private(path, "ROUTER_USER=admin\nROUTER_PASS=secret\n")
        real_fstat = os.fstat

        def fake_fstat(fd: int) -> types.SimpleNamespace:
            st = real_fstat(fd)
            return types.SimpleNamespace(st_mode=st.st_mode, st_uid=st.st_uid + 1)

        with mock.patch.object(router.os, "fstat", side_effect=fake_fstat):
            with self.assertLogs(router.logger, level="WARNING") as logs:
                self.assertEqual(router.load_env_file(path), {})
        self.assertTrue(any("owned by uid" in line for line in logs.output))

    def test_resolve_setting_precedence(self) -> None:
        env_values = {"ROUTER_USER": "from-file", "ROUTER_PASS": "file-pass"}
        with mock.patch.dict(os.environ, {"ROUTER_USER": "from-env"}, clear=False):
            self.assertEqual(router.resolve_setting(env_values, "ROUTER_USER"), "from-env")
            self.assertEqual(router.resolve_setting(env_values, "ROUTER_PASS"), "file-pass")
            self.assertEqual(router.resolve_setting(env_values, "MISSING", "dflt"), "dflt")

    def test_child_env_strips_router_credentials(self) -> None:
        with mock.patch.dict(
            os.environ,
            {"ROUTER_PASS": "secret", "ROUTER_USER": "admin", "ROUTER_LOG_FILE": "/tmp/x", "KEEP": "1"},
            clear=False,
        ):
            env = router.child_env()
            self.assertNotIn("ROUTER_PASS", env)
            self.assertNotIn("ROUTER_USER", env)
            self.assertNotIn("ROUTER_LOG_FILE", env)
            self.assertEqual(env.get("KEEP"), "1")
            self.assertIn("ROUTER_PASS", os.environ)


class ExcludeFilterTests(unittest.TestCase):
    def test_parse_and_match(self) -> None:
        filters = router.parse_exclude_filters(
            ["100.64.0.0/10", "198.51.100.7", "203.0.113.", "2001:db8:", "2001:db8:1::/48"]
        )
        self.assertTrue(router.ip_is_excluded("100.64.12.34", filters))
        self.assertTrue(router.ip_is_excluded("198.51.100.7", filters))
        self.assertTrue(router.ip_is_excluded("203.0.113.55", filters))
        self.assertTrue(router.ip_is_excluded("2001:db8::1", filters))
        self.assertTrue(router.ip_is_excluded("2001:db8:1::5", filters))
        self.assertFalse(router.ip_is_excluded("8.8.8.8", filters))
        self.assertFalse(router.ip_is_excluded("2001:db9::1", filters))
        self.assertFalse(router.ip_is_excluded("not-an-ip", filters))

    def test_invalid_values_are_rejected(self) -> None:
        for bad in ("", "999.1.1.1", "100.64.0.0/99", "1.2.3.4.5.", ":", "2001:db8::/129"):
            with self.subTest(bad=bad):
                if bad == "":
                    self.assertEqual(router.parse_exclude_filters([bad]), ())
                    continue
                with self.assertRaises(ValueError):
                    router.parse_exclude_filters([bad])

    def test_empty_filters_never_match(self) -> None:
        self.assertFalse(router.ip_is_excluded("8.8.8.8", ()))


class HistoryTests(StateDirTestCase):
    def test_load_recent_ips_order_dedupe_and_limit(self) -> None:
        write_private(
            self.history,
            "2026-01-01 00:00:00  1.1.1.1 -> 8.8.8.8  (wan, 1.0s)\n"
            "malformed line\n"
            "2026-01-01 00:01:00  unknown -> 9.9.9.9  (wan, 1.0s)\n"
            "2026-01-01 00:02:00  9.9.9.9 -> 8.8.8.8  (wan, 1.0s)\n",
        )
        self.assertEqual(router.load_recent_ips(5), ["8.8.8.8", "9.9.9.9"])
        self.assertEqual(router.load_recent_ips(1), ["8.8.8.8"])
        self.assertEqual(router.load_recent_ips(2), ["8.8.8.8", "9.9.9.9"])
        self.assertEqual(router.load_recent_ips(0), [])
        self.assertEqual(router.load_recent_ips(-1), [])

    def test_missing_history_is_empty(self) -> None:
        self.assertEqual(router.read_history_lines(), [])
        self.assertEqual(router.load_recent_ips(), [])
        self.assertIsNone(
            router.load_cached_public_ip(str(self.state / "missing.log"))
        )

    def test_cached_public_ip_uses_history_and_log_without_network(self) -> None:
        write_private(
            self.history,
            "2026-12-23 02:10:02  1.1.1.1 -> 8.8.8.8  (wan, 31s)\n",
        )
        log_path = self.state / "router.log"
        write_private(
            log_path,
            "2026-12-23 02:10:02 [INFO] Old IP: 1.1.1.1 | New IP: 8.8.8.8 "
            "(via https://2ip.io/, 31.0s)\n"
            "2026-12-23 02:24:37 [INFO] Current public IP (https://2ip.io/): 8.8.8.8\n",
        )
        self.assertEqual(router.load_cached_public_ip(str(log_path)), "8.8.8.8")

        write_private(
            log_path,
            "2026-12-23 02:24:37 [INFO] Current public IP (https://2ip.io/): 8.8.8.8\n"
            "2026-12-23 02:30:00 [INFO] Current public IP (https://2ip.io/): 9.9.9.9\n",
        )
        self.assertEqual(router.load_cached_public_ip(str(log_path)), "9.9.9.9")

        write_private(
            self.history,
            "2026-12-23 02:40:02  9.9.9.9 -> 1.1.1.1  (wan, 20s)\n",
        )
        self.assertEqual(router.load_cached_public_ip(str(log_path)), "1.1.1.1")

        write_private(self.history, "")
        write_private(
            log_path,
            "2026-12-23 02:20:00 [INFO] Old IP: 1.1.1.1 | New IP: 9.9.9.9 "
            "(via https://2ip.io/, 17s)\n",
        )
        self.assertEqual(router.load_cached_public_ip(str(log_path)), "9.9.9.9")

    def test_cached_public_ip_ignores_symlink_log_and_invalid_ip(self) -> None:
        write_private(
            self.history,
            "2026-12-23 02:10:02  1.1.1.1 -> 8.8.8.8  (wan, 31s)\n",
        )
        target = self.state / "real.log"
        write_private(
            target,
            "2026-12-23 02:30:00 [INFO] Current public IP (x): 9.9.9.9\n",
        )
        log_path = self.state / "link.log"
        os.symlink(target, log_path)
        self.assertEqual(router.load_cached_public_ip(str(log_path)), "8.8.8.8")

        log_path.unlink()
        write_private(
            self.history,
            "2026-12-23 02:10:02  1.1.1.1 -> 192.168.1.1  (wan, 31s)\n",
        )
        write_private(
            log_path,
            "2026-12-23 02:30:00 [INFO] Current public IP (x): 192.168.1.2\n",
        )
        self.assertIsNone(router.load_cached_public_ip(str(log_path)))

    def test_symlink_history_is_rejected(self) -> None:
        target = self.state / "real-history"
        write_private(target, "2026-01-01 00:00:00  a -> 8.8.8.8  (wan, 1.0s)\n")
        os.symlink(target, self.history)
        with self.assertRaises(RuntimeError):
            router.read_history_lines()
        self.assertEqual(router.load_recent_ips(5), [])
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(5)
        self.assertIn("Could not read IP history", out.getvalue())
        self.assertNotIn("8.8.8.8", out.getvalue())

    def test_show_history_prints_last_n(self) -> None:
        lines = [f"2026-01-01 00:00:0{i}  a -> 8.8.8.{i}  (wan, 1.0s)" for i in range(1, 5)]
        write_private(self.history, "\n".join(lines) + "\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(2)
        text = out.getvalue()
        self.assertIn("8.8.8.3", text)
        self.assertIn("8.8.8.4", text)
        self.assertNotIn("8.8.8.1", text)

    def test_append_creates_private_history_and_trims(self) -> None:
        with mock.patch.object(router, "HISTORY_MAX_LINES", 3):
            for index in range(1, 6):
                router.append_ip_history(
                    f"198.51.100.{index}", f"203.0.113.{index}", "wan", float(index)
                )
        st = self.history.stat()
        self.assertEqual(stat.S_IMODE(st.st_mode), 0o600)
        lines = self.history.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(lines), 3)
        self.assertIn("203.0.113.3", lines[0])
        self.assertIn("203.0.113.5", lines[-1])

    def test_append_refuses_symlink_history(self) -> None:
        target = self.state / "target-history"
        write_private(target, "keep me\n")
        os.symlink(target, self.history)
        with self.assertLogs(router.logger, level="WARNING") as logs:
            router.append_ip_history("1.1.1.1", "8.8.8.8", "wan", 1.0)
        self.assertEqual(target.read_text(encoding="utf-8"), "keep me\n")
        self.assertTrue(os.path.islink(self.history))
        self.assertTrue(any("Could not write IP history" in line for line in logs.output))


class RetryStateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.base_kwargs = dict(
            base="https://192.168.100.1",
            username="admin",
            password="pw",
            mode="wan",
            dry_run=False,
            no_wait=False,
            timeout=30,
            exclude_filters=(),
        )

    def test_rejected_candidate_never_replaces_old_ip_baseline(self) -> None:
        calls: list[dict[str, object]] = []
        outcomes = [
            (False, "198.51.100.2", 1.0),
            (True, "198.51.100.3", 2.5),
        ]

        def fake_run_once(**kwargs: object) -> tuple[bool, str | None, float]:
            snapshot = dict(kwargs)
            snapshot["avoid_ips"] = set(kwargs["avoid_ips"])  # type: ignore[arg-type]
            calls.append(snapshot)
            return outcomes.pop(0)  # type: ignore[return-value]

        with mock.patch.object(router, "load_recent_ips", return_value=["198.51.100.9"]):
            changed, new_ip, elapsed = router.run_attempts(
                **self.base_kwargs,
                old_ip="198.51.100.1",
                retries=1,
                history_size=5,
                run_once_func=fake_run_once,
            )
        self.assertTrue(changed)
        self.assertEqual(new_ip, "198.51.100.3")
        self.assertEqual(elapsed, 2.5)
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0]["old_ip"], "198.51.100.1")
        self.assertEqual(calls[1]["old_ip"], "198.51.100.1")
        self.assertEqual(calls[0]["avoid_ips"], {"198.51.100.9", "198.51.100.1"})
        self.assertEqual(
            calls[1]["avoid_ips"],
            {"198.51.100.9", "198.51.100.1", "198.51.100.2"},
        )

    def test_all_failed_attempts_keep_baseline_and_avoid_rejected(self) -> None:
        calls: list[dict[str, object]] = []
        outcomes = [
            (False, "198.51.100.2", 1.0),
            (False, "198.51.100.3", 2.0),
        ]

        def fake_run_once(**kwargs: object) -> tuple[bool, str | None, float]:
            snapshot = dict(kwargs)
            snapshot["avoid_ips"] = set(kwargs["avoid_ips"])  # type: ignore[arg-type]
            calls.append(snapshot)
            return outcomes.pop(0)  # type: ignore[return-value]

        with mock.patch.object(router, "load_recent_ips", return_value=[]):
            changed, new_ip, elapsed = router.run_attempts(
                **self.base_kwargs,
                old_ip="198.51.100.1",
                retries=1,
                history_size=5,
                run_once_func=fake_run_once,
            )
        self.assertFalse(changed)
        self.assertEqual(new_ip, "198.51.100.3")
        self.assertEqual(elapsed, 2.0)
        self.assertEqual([c["old_ip"] for c in calls], ["198.51.100.1", "198.51.100.1"])
        self.assertEqual(calls[1]["avoid_ips"], {"198.51.100.1", "198.51.100.2"})

    def test_history_is_avoided_even_without_retries(self) -> None:
        calls: list[dict[str, object]] = []

        def fake_run_once(**kwargs: object) -> tuple[bool, str | None, float]:
            snapshot = dict(kwargs)
            snapshot["avoid_ips"] = set(kwargs["avoid_ips"])  # type: ignore[arg-type]
            calls.append(snapshot)
            return True, "198.51.100.5", 1.0

        with mock.patch.object(router, "load_recent_ips", return_value=["198.51.100.5"]):
            changed, new_ip, _ = router.run_attempts(
                **self.base_kwargs,
                old_ip="198.51.100.1",
                retries=0,
                history_size=5,
                run_once_func=fake_run_once,
            )
        self.assertTrue(changed)
        self.assertEqual(new_ip, "198.51.100.5")
        self.assertEqual(len(calls), 1)
        self.assertIn("198.51.100.5", calls[0]["avoid_ips"])
        self.assertIn("198.51.100.1", calls[0]["avoid_ips"])

    def test_no_old_ip_baseline_avoids_only_rejected_candidates(self) -> None:
        calls: list[dict[str, object]] = []
        outcomes = [
            (False, "198.51.100.2", 1.0),
            (True, "198.51.100.3", 2.0),
        ]

        def fake_run_once(**kwargs: object) -> tuple[bool, str | None, float]:
            snapshot = dict(kwargs)
            snapshot["avoid_ips"] = set(kwargs["avoid_ips"])  # type: ignore[arg-type]
            calls.append(snapshot)
            return outcomes.pop(0)  # type: ignore[return-value]

        with mock.patch.object(router, "load_recent_ips", return_value=[]):
            changed, new_ip, _ = router.run_attempts(
                **self.base_kwargs,
                old_ip=None,
                retries=1,
                history_size=5,
                run_once_func=fake_run_once,
            )
        self.assertTrue(changed)
        self.assertEqual(new_ip, "198.51.100.3")
        self.assertIsNone(calls[0]["old_ip"])
        self.assertIsNone(calls[1]["old_ip"])
        self.assertEqual(calls[1]["avoid_ips"], {"198.51.100.2"})


class RouterValidationTests(unittest.TestCase):
    def test_router_base_url_accepts_https(self) -> None:
        self.assertEqual(router.router_base_url("https://192.168.100.1"), "https://192.168.100.1")
        self.assertEqual(router.router_base_url("https://192.168.100.1/"), "https://192.168.100.1")
        self.assertEqual(router.router_base_url("https://router.local:8443"), "https://router.local:8443")
        self.assertEqual(router.router_base_url("https://[fd00::1]:8443"), "https://[fd00::1]:8443")

    def test_router_base_url_rejects_unsafe_values(self) -> None:
        bad_values = (
            "http://192.168.100.1",
            "https://",
            "https://user:pw@192.168.100.1",
            "https://192.168.100.1/path",
            "https://192.168.100.1/?x=1",
            "https://192.168.100.1:99999",
            "https://bad host",
            "ftp://192.168.100.1",
        )
        for value in bad_values:
            with self.subTest(value=value):
                with self.assertRaises(argparse.ArgumentTypeError):
                    router.router_base_url(value)

    def test_numeric_validators(self) -> None:
        self.assertEqual(router.positive_int("5"), 5)
        self.assertEqual(router.nonnegative_int("0"), 0)
        for bad in ("0", "-1", "x"):
            with self.assertRaises(argparse.ArgumentTypeError):
                router.positive_int(bad)
        for bad in ("-1", "x"):
            with self.assertRaises(argparse.ArgumentTypeError):
                router.nonnegative_int(bad)

    def test_wan_domain_validator(self) -> None:
        good = "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1"
        self.assertEqual(router.wan_domain_arg(good), good)
        with self.assertRaises(argparse.ArgumentTypeError):
            router.wan_domain_arg("InternetGatewayDevice.WANDevice.1")

    def test_plausible_public_ip(self) -> None:
        for good in ("8.8.8.8", "41.238.166.220", "100.64.0.1", "2606:4700:4700::1111"):
            with self.subTest(good=good):
                self.assertTrue(router.is_plausible_public_ip(ipaddress.ip_address(good)))
        for bad in (
            "192.168.1.1",
            "10.0.0.1",
            "172.16.0.1",
            "127.0.0.1",
            "169.254.1.1",
            "0.0.0.0",
            "fc00::1",
            "fe80::1",
            "2001:db8::1",
        ):
            with self.subTest(bad=bad):
                self.assertFalse(router.is_plausible_public_ip(ipaddress.ip_address(bad)))


class FakeResponse:
    def __init__(self, body: str = "", status: int = 200, url: str = "https://192.168.100.1/index.asp"):
        self._body = body.encode("utf-8")
        self.status = status
        self._url = url

    def read(self, size: int = -1) -> bytes:
        return self._body if size < 0 else self._body[:size]

    def geturl(self) -> str:
        return self._url

    def __enter__(self) -> "FakeResponse":
        return self

    def __exit__(self, *exc: object) -> bool:
        return False


class FakeOpener:
    def __init__(self, response: FakeResponse | Exception):
        self.response = response

    def open(self, req: object, timeout: float = 0) -> FakeResponse:
        if isinstance(self.response, Exception):
            raise self.response
        return self.response


class RecordingOpener:
    def __init__(self, responses: list[FakeResponse | Exception]):
        self.responses = list(responses)
        self.requests: list[object] = []

    def open(self, req: object, timeout: float = 0) -> FakeResponse:
        self.requests.append(req)
        item = self.responses.pop(0)
        if isinstance(item, Exception):
            raise item
        return item


class CaCertTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="rotate-ip-ca-")
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.ca = self.root / "ca.crt"
        self.ca.write_text("-----BEGIN CERTIFICATE-----\ndummy\n-----END CERTIFICATE-----\n", encoding="utf-8")

    def test_resolve_ca_cert_precedence_and_missing(self) -> None:
        missing = self.root / "missing.crt"
        with mock.patch.object(router, "DEFAULT_CA_CERT", missing), \
                mock.patch.object(router, "CONFIGURED_CA_CERT", None):
            self.assertIsNone(router.resolve_ca_cert())
            with mock.patch.object(router, "DEFAULT_CA_CERT", self.ca):
                self.assertEqual(router.resolve_ca_cert(), self.ca)
            self.assertEqual(router.resolve_ca_cert(self.ca), self.ca)
            with mock.patch.object(router, "CONFIGURED_CA_CERT", self.ca):
                self.assertEqual(router.resolve_ca_cert(), self.ca)
            with self.assertRaises(RuntimeError):
                router.resolve_ca_cert(missing)
            with mock.patch.object(router, "CONFIGURED_CA_CERT", missing):
                with self.assertRaises(RuntimeError):
                    router.resolve_ca_cert()

    def test_ca_cert_arg_rejects_missing_file(self) -> None:
        self.assertEqual(router.ca_cert_arg(str(self.ca)), self.ca)
        with self.assertRaises(argparse.ArgumentTypeError):
            router.ca_cert_arg(str(self.root / "missing.crt"))

    def test_verified_context_loads_local_ca(self) -> None:
        fake_ctx = mock.MagicMock()
        with mock.patch.object(router, "resolve_ca_cert", return_value=self.ca), \
                mock.patch.object(router.ssl, "create_default_context", return_value=fake_ctx):
            ctx = router.router_ssl_context()
        self.assertIs(ctx, fake_ctx)
        fake_ctx.load_verify_locations.assert_called_once_with(cafile=str(self.ca))
        self.assertTrue(fake_ctx.check_hostname)
        self.assertEqual(fake_ctx.verify_mode, router.ssl.CERT_REQUIRED)

    def test_unverified_fallback_warns_when_no_ca(self) -> None:
        fake_ctx = mock.MagicMock()
        with mock.patch.object(router, "resolve_ca_cert", return_value=None), \
                mock.patch.object(router.ssl, "create_default_context", return_value=fake_ctx), \
                self.assertLogs(router.logger, level="WARNING") as logs:
            ctx = router.router_ssl_context()
        self.assertIs(ctx, fake_ctx)
        self.assertFalse(fake_ctx.check_hostname)
        self.assertEqual(fake_ctx.verify_mode, router.ssl.CERT_NONE)
        self.assertTrue(any("verification disabled" in line for line in logs.output))


class JsObjectParserTests(unittest.TestCase):
    def test_parse_escaping_calls_dedupe_and_secret_masking(self) -> None:
        html = """
        function Thing(domain,username,password,psk,key,ssid,serial,ModelName,safeValue) {}
        new Thing("InternetGatewayDevice.Thing.1","admin","s3cret","pskval","keyval","HiddenNet","SN123","HG8145V5","hello\\x5fworld");
        new Thing("InternetGatewayDevice.Thing.1","admin","other","other","other","OtherNet","SN999","Other","duplicate");
        function Other(domain,token,pin,VendorSN,BeaconType) {}
        new Other("d2","tok123","1234","SERIAL9","11i");
        """
        objects = router.parse_js_objects(html)
        self.assertEqual(len(objects["Thing"]), 1)
        row = objects["Thing"][0]
        self.assertEqual(row["domain"], "InternetGatewayDevice.Thing.1")
        self.assertEqual(row["safeValue"], "hello_world")
        for secret_field in ("username", "password", "psk", "key", "ssid", "serial"):
            self.assertEqual(row[secret_field], "***")
        self.assertEqual(row["ModelName"], "HG8145V5")
        other = objects["Other"][0]
        self.assertEqual(other["token"], "***")
        self.assertEqual(other["pin"], "***")
        self.assertEqual(other["VendorSN"], "***")
        self.assertEqual(other["BeaconType"], "11i")
        self.assertNotIn("s3cret", str(objects))
        self.assertNotIn("HiddenNet", str(objects))
        self.assertNotIn("tok123", str(objects))

    def test_unescape_handles_hex_and_quotes(self) -> None:
        self.assertEqual(router.js_unescape(r"ERROR\x5fNONE"), "ERROR_NONE")
        self.assertEqual(router.js_unescape(r'a\"b'), 'a"b')


class StatusParsingTests(unittest.TestCase):
    def test_device_optical_wan_wifi_devices_and_dhcp_parsers(self) -> None:
        device_html = """
        function stDeviceInfo(domain,ModelName,HardwareVersion,SoftwareVersion,VendorID,ReleaseTime){}
        new stDeviceInfo("InternetGatewayDevice.DeviceInfo","HG8145V5","26AD.A","V5R022C10S445","HWTC","2026-07-07_20:58:02");
        function ONTInfo(domain,ONTID,Status){}
        new ONTInfo("InternetGatewayDevice.X_HW_DEBUG.AMP.ONT","16","O5");
        var cpuUsed = '13%'; var memUsed = '52%'; var dev_uptime = '3725';
        """
        device, pon = router.parse_device_status(device_html)
        self.assertEqual(device["model"], "HG8145V5")
        self.assertEqual(device["software"], "V5R022C10S445")
        self.assertEqual(device["cpu"], "13%")
        self.assertEqual(device["memory"], "52%")
        self.assertEqual(device["uptime_s"], 3725)
        self.assertEqual(device["uptime"], "1h 2m 5s")
        self.assertEqual(pon, {"status": "O5", "ont_id": "16"})

        optical_html = """
        function stOpticInfo(domain,LinkStatus,transOpticPower,revOpticPower,voltage,temperature,bias,rfRxPower,rfOutputPower,VendorName,VendorSN){}
        new stOpticInfo("InternetGatewayDevice.X_HW_DEBUG.AMP.Optic","ok","2.22","-16.80","3376","43","10","--","--","HUAWEI","SERIAL123");
        """
        optical = router.parse_optical_info(optical_html)
        self.assertEqual(optical["link"], "ok")
        self.assertEqual(optical["rx_power_dbm"], "-16.80")
        self.assertEqual(optical["tx_power_dbm"], "2.22")
        self.assertEqual(optical["voltage_mv"], "3376")
        self.assertNotIn("SERIAL123", str(optical))
        self.assertEqual(router.format_voltage("3376"), "3.38 V")

        wan_html = """
        function WanPPPDynamic(domain,ConnectionStatus,ConnectionTrigger,LastConnectionError,IPAddress,Gateway,dnsstr,StaticRouteInfo,Uptime,PPPoEACName,ConnectionControl){}
        new WanPPPDynamic("InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1","Connected","AlwaysOn","ERROR_NONE","156.215.80.71","10.45.16.60","163.121.128.134,163.121.128.135","","1044","MAADI2","4294967295");
        function WanIPDynamic(domain,ConnectionStatus,ConnectionTrigger,LastConnectionError,IPAddress,SubnetMask,Gateway,dnsstr,DHCPLeaseTime,DHCPLeaseTimeRemaining,NTPServer,TimeZoneInfo,SIPServer,StaticRouteInfo,Uptime){}
        new WanIPDynamic("InternetGatewayDevice.WANDevice.1.WANConnectionDevice.2.WANIPConnection.1","Connected","AlwaysOn","ERROR_NONE","","","","","0","0","","","","","1051");
        """
        wan = router.parse_wan_dynamic(wan_html)
        self.assertEqual(len(wan["pppoe"]), 1)
        pppoe = wan["pppoe"][0]
        self.assertEqual(pppoe["status"], "Connected")
        self.assertEqual(pppoe["ip"], "156.215.80.71")
        self.assertEqual(pppoe["dns"], "163.121.128.134,163.121.128.135")
        self.assertEqual(pppoe["uptime"], "17m 24s")
        self.assertEqual(len(wan["ip"]), 1)
        self.assertEqual(wan["ip"][0]["uptime"], "17m 31s")

        wifi_html = """
        function stWlan(domain,enable,name,ssid,BeaconType,BasicEncrypt,BasicAuth,WPAEncrypt,WPAAuth,IEEE11iEncrypt,IEEE11iAuth,WPAand11iEncrypt,WPAand11iAuth,Channel,LowerLayers,X_HW_Standard,RegulatoryDomain,X_HW_HT20,TransmitPower,X_HW_ServiceEnable,wlHide,wmmEnable,DeviceNum,AutoChannelEnable){}
        new stWlan("InternetGatewayDevice.LANDevice.1.WLANConfiguration.1","1","ath0","HiddenHome","11i","","","TKIPEncryption","PSKAuthentication","AESEncryption","PSKAuthentication","TKIPandAESEncryption","PSKAuthentication","5","x","11bgn","EG","0","100","1","1","1","32","1");
        new stWlan("InternetGatewayDevice.LANDevice.1.WLANConfiguration.5","1","ath4","HiddenHome5","11i","","","TKIPEncryption","PSKAuthentication","AESEncryption","PSKAuthentication","TKIPandAESEncryption","PSKAuthentication","36","x","11ac","EG","3","100","1","1","1","32","1");
        """
        wifi = router.parse_wifi_info(wifi_html)
        self.assertEqual(len(wifi), 2)
        self.assertEqual(wifi[0]["band"], "2.4 GHz")
        self.assertEqual(wifi[0]["security"], "WPA2-PSK (AES)")
        self.assertTrue(wifi[0]["hidden_ssid"])
        self.assertTrue(wifi[0]["wmm"])
        self.assertEqual(wifi[1]["band"], "5 GHz")
        self.assertEqual(wifi[1]["channel"], "36")
        self.assertNotIn("HiddenHome", str(wifi))

        devices_html = """
        function USERDev(Domain,IpAddr,MacAddr,PortID,IpType,DevType,DevStatus,PortType,time,HostName,RSSI,NegotiatedRate){}
        new USERDev("InternetGatewayDevice.LANDevice.1.X_HW_UserDev.1","192.168.100.2","3c:52:82:5e:77:83","LAN4","DHCP","","Online","ETH","0:17","Desktop","0","1000");
        new USERDev("InternetGatewayDevice.LANDevice.1.X_HW_UserDev.1","192.168.100.2","3c:52:82:5e:77:83","LAN4","DHCP","","Online","ETH","0:17","Desktop","0","1000");
        new USERDev("InternetGatewayDevice.LANDevice.1.X_HW_UserDev.2","192.168.100.5","7c:76:68:8e:8e:bc","SSID5","DHCP","HUAWEI:android:PAR","Online","WIFI","0:11","HUAWEI_nova","-70","234");
        """
        devices = router.parse_connected_devices(devices_html)
        self.assertEqual(len(devices), 2)
        self.assertEqual(devices[0]["hostname"], "Desktop")
        self.assertEqual(devices[1]["connection"], "WIFI")
        clients = router.wifi_clients_from_devices(devices)
        self.assertEqual(len(clients), 1)
        self.assertEqual(clients[0]["ip"], "192.168.100.5")

        dhcp_html = """
        function stDhcp(domain,Enable,ipAddress,macAddress){}
        new stDhcp("InternetGatewayDevice.LANDevice.1.LANHostConfigManagement.DHCPStaticAddress.1","1","192.168.100.50","3c:52:82:5e:77:83");
        """
        reservations = router.parse_dhcp_static(dhcp_html)
        self.assertEqual(
            reservations,
            [
                {
                    "domain": "InternetGatewayDevice.LANDevice.1.LANHostConfigManagement.DHCPStaticAddress.1",
                    "enabled": True,
                    "ip": "192.168.100.50",
                    "mac": "3c:52:82:5e:77:83",
                }
            ],
        )

    def test_dashboard_and_json_outputs_stay_serializable_without_secrets(self) -> None:
        data = {
            "device": {
                "model": "HG8145V5",
                "software": "V5R022C10S445",
                "uptime": "1h 2m 5s",
                "uptime_s": 3725,
                "cpu": "13%",
                "memory": "52%",
            },
            "pon": {"status": "O5", "ont_id": "16"},
            "wan": {
                "pppoe": [
                    {
                        "domain": "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1",
                        "status": "Connected",
                        "ip": "156.215.80.71",
                        "gateway": "10.45.16.60",
                        "dns": "163.121.128.134",
                        "uptime": "17m 24s",
                        "ac": "MAADI2",
                        "trigger": "AlwaysOn",
                        "error": "ERROR_NONE",
                    }
                ],
                "ip": [
                    {
                        "domain": "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.4.WANIPConnection.1",
                        "status": "Connected",
                        "ip": "10.134.188.9",
                    }
                ],
            },
            "optical": {
                "link": "ok",
                "rx_power_dbm": "-16.80",
                "tx_power_dbm": "2.22",
                "temperature_c": "43",
                "voltage_mv": "3376",
                "bias_ma": "10",
                "los": "0",
            },
            "wifi": [
                {
                    "band": "2.4 GHz",
                    "enabled": True,
                    "channel": "5",
                    "standard": "11bgn",
                    "security": "WPA2-PSK (AES)",
                    "hidden_ssid": True,
                    "auto_channel": True,
                }
            ],
            "devices": [
                {
                    "hostname": "Desktop",
                    "ip": "192.168.100.2",
                    "mac": "3c:52:82:5e:77:83",
                    "connection": "ETH",
                    "interface": "LAN4",
                    "status": "Online",
                    "rssi_dbm": "0",
                    "rate_mbps": "1000",
                    "connected": "0:17",
                }
            ],
            "dhcp_static": [],
            "errors": ["Wi-Fi status: HTTP 500"],
        }
        text = router.format_status_dashboard(data)
        self.assertIn("HG8145V5", text)
        self.assertIn("Connected", text)
        self.assertIn("-16.80 dBm", text)
        self.assertIn("WPA2-PSK (AES)", text)
        self.assertIn("192.168.100.2", text)
        self.assertIn("Wi-Fi status: HTTP 500", text)
        self.assertNotIn("HiddenHome", text)
        self.assertIn("O5 (Operational)", text)
        self.assertIn("WAN (PPPoE)", text)
        self.assertIn("WANConnectionDevice.1.WANPPPConnection.1", text)
        self.assertIn("Connected devices: 1 online", text)
        self.assertIn("Last boot:", text)
        self.assertNotIn("(3725s)", text)
        self.assertNotIn(
            "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1",
            text,
        )
        self.assertIn("HG8145V5", json.dumps(data))
        json.dumps(data)


def assert_no_terminal_controls(testcase: unittest.TestCase, text: str) -> None:
    testcase.assertNotIn("\x1b", text)
    testcase.assertNotIn("\x07", text)
    testcase.assertNotIn("\x85", text)
    testcase.assertIsNone(
        re.search(r"[\x00-\x09\x0b-\x1f\x7f-\x9f]", text),
        f"raw terminal control found in: {text!r}",
    )


BAD_ROUTER_TEXT = (
    "\x1b[31mMálaga\x1b[0m"
    "\x1b]0;owned-title\x07"
    "\x1b]8;;https://evil.invalid\x1b\\Link\x1b]8;;\x1b\\"
    "\n\t测试\x07\x85\x00"
)
CLEAN_ROUTER_TEXT = "MálagaLink 测试"


class RouterDisplaySanitizationTests(unittest.TestCase):
    def test_display_sanitizer_strips_escape_sequences_and_controls(self) -> None:
        self.assertEqual(
            router.sanitize_display_text(
                "\x1b[31mRed\x1b[0m "
                "\x1b]0;title\x07"
                "\x1b]8;;https://evil.invalid\x1b\\Link\x1b]8;;\x1b\\"
                "\x00\x07\n\tCafé\x9b2J\u0085测试 \x7f\x80"
            ),
            "Red Link Café 测试",
        )
        self.assertEqual(router.sanitize_display_text(BAD_ROUTER_TEXT), CLEAN_ROUTER_TEXT)
        self.assertEqual(router.sanitize_display_text(None), "")
        self.assertEqual(router.sanitize_display_text("  普通  café  "), "普通 café")

    def test_ellipsize_sanitizes_before_measuring_width(self) -> None:
        self.assertEqual(
            router.ellipsize("\x1b[31mabcdefghij\x1b[0m", 8),
            "abcdefg…",
        )
        self.assertEqual(
            router.ellipsize("\x1b]0;title\x07" + "é" * 10, 6),
            "ééééé…",
        )

    def test_all_text_reports_strip_router_terminal_injection(self) -> None:
        devices = [
            {
                "hostname": BAD_ROUTER_TEXT,
                "ip": "192.168.100.2\n",
                "mac": "aa:bb:cc:dd:ee:ff\x1b[31m",
                "connection": "WIFI",
                "interface": BAD_ROUTER_TEXT,
                "status": "\x1b[32mOnline\x1b[0m",
                "rssi_dbm": "\x1b[31m-41\x1b[0m",
                "rate_mbps": "390\n",
                "connected": BAD_ROUTER_TEXT,
            }
        ]
        error = f"fetch failed: {BAD_ROUTER_TEXT}"
        radio = {
            "domain": "InternetGatewayDevice.LANDevice.1.WLANConfiguration.5",
            "band": BAD_ROUTER_TEXT,
            "enabled": True,
            "channel": "\x1b[31m36\x1b[0m",
            "standard": BAD_ROUTER_TEXT,
            "security": BAD_ROUTER_TEXT,
            "hidden_ssid": True,
            "wmm": True,
            "auto_channel": True,
            "max_clients": BAD_ROUTER_TEXT,
            "transmit_power": BAD_ROUTER_TEXT,
        }
        status_report = {
            "device": {
                "model": "\x1b[31mHG8145V5\x1b[0m",
                "hardware": BAD_ROUTER_TEXT,
                "software": BAD_ROUTER_TEXT,
                "uptime": BAD_ROUTER_TEXT,
                "cpu": BAD_ROUTER_TEXT,
                "memory": BAD_ROUTER_TEXT,
            },
            "pon": {"status": BAD_ROUTER_TEXT, "ont_id": BAD_ROUTER_TEXT},
            "wan": {
                "pppoe": [
                    {
                        "domain": BAD_ROUTER_TEXT,
                        "status": BAD_ROUTER_TEXT,
                        "ip": BAD_ROUTER_TEXT,
                        "gateway": BAD_ROUTER_TEXT,
                        "dns": BAD_ROUTER_TEXT,
                        "uptime": BAD_ROUTER_TEXT,
                        "ac": BAD_ROUTER_TEXT,
                        "trigger": BAD_ROUTER_TEXT,
                        "error": BAD_ROUTER_TEXT,
                    }
                ],
                "ip": [
                    {
                        "domain": BAD_ROUTER_TEXT,
                        "status": BAD_ROUTER_TEXT,
                        "ip": BAD_ROUTER_TEXT,
                    }
                ],
            },
            "optical": {
                "link": BAD_ROUTER_TEXT,
                "rx_power_dbm": BAD_ROUTER_TEXT,
                "tx_power_dbm": BAD_ROUTER_TEXT,
                "los": BAD_ROUTER_TEXT,
                "temperature_c": BAD_ROUTER_TEXT,
                "voltage_mv": BAD_ROUTER_TEXT,
                "bias_ma": BAD_ROUTER_TEXT,
            },
            "wifi": [radio],
            "devices": devices,
            "dhcp_static": [
                {
                    "ip": BAD_ROUTER_TEXT,
                    "mac": BAD_ROUTER_TEXT,
                    "enabled": True,
                }
            ],
            "errors": [error],
        }
        filter_report = {
            "filter": {
                "available": True,
                "enabled": True,
                "policy": "whitelist",
                "rules": [
                    {
                        "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
                        "ssid": BAD_ROUTER_TEXT,
                        "mac": BAD_ROUTER_TEXT,
                        "device_name": BAD_ROUTER_TEXT,
                    }
                ],
            },
            "wifi": [radio],
            "devices": devices,
            "errors": [error],
        }
        rendered = {
            "device_lines": "\n".join(router.format_device_lines(devices)),
            "status": router.format_status_dashboard(status_report),
            "devices": router.format_devices_report(
                {"devices": devices, "online": 1, "errors": [error]}
            ),
            "wifi": router.format_wifi_report(
                {"wifi": [radio], "clients": devices, "errors": [error]}
            ),
            "mac_filter": router.format_mac_filter_report(filter_report),
            "management": "\n".join(
                router.format_management_screen(filter_report, error)
            ),
        }
        for label, text in rendered.items():
            with self.subTest(label=label):
                assert_no_terminal_controls(self, text)
                self.assertNotIn("owned-title", text)
                self.assertNotIn("evil.invalid", text)
                self.assertIn("Málaga", text)
                self.assertIn("测试", text)
        self.assertIn("Model    : HG8145V5", rendered["status"])
        self.assertNotIn("(unsupported)", rendered["status"])

    def test_discover_pppoe_wan_sanitizes_logged_router_status(self) -> None:
        domain = "InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1"
        html = (
            f'new WanPPPDynamic("{domain}", '
            f'"Connected{BAD_ROUTER_TEXT}");\n'
        )
        opener = FakeOpener(FakeResponse(body=html))
        with self.assertLogs(router.logger, level="INFO") as logs:
            found = router.discover_pppoe_wan(opener, "https://192.168.100.1")
        self.assertEqual(found, domain)
        rendered = "\n".join(logs.output)
        assert_no_terminal_controls(self, rendered)
        self.assertNotIn("owned-title", rendered)
        self.assertNotIn("evil.invalid", rendered)
        self.assertIn("Málaga", rendered)
        self.assertIn("测试", rendered)

    def test_json_output_sanitizes_router_fields_without_mutating_payload(self) -> None:
        report = {
            "devices": [
                {
                    "hostname": BAD_ROUTER_TEXT,
                    "ip": "192.168.100.2",
                    "mac": "aa:bb:cc:dd:ee:ff",
                    "connection": "WIFI",
                    "interface": BAD_ROUTER_TEXT,
                    "status": "Online",
                }
            ],
            "online": 1,
            "errors": [f"boom: {BAD_ROUTER_TEXT}"],
        }
        out = io.StringIO()
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_session_model"), \
                mock.patch.object(router, "logout"), \
                mock.patch.object(router, "collect_devices_report", return_value=report), \
                contextlib.redirect_stdout(out):
            result = router.show_connected_devices(
                "https://192.168.100.1", "admin", "pw", as_json=True
            )
        rendered = out.getvalue()
        self.assertNotIn("\x1b", rendered)
        self.assertNotIn("\x07", rendered)
        self.assertNotIn("\x85", rendered)
        self.assertNotIn("owned-title", rendered)
        self.assertNotIn("evil.invalid", rendered)
        parsed = json.loads(rendered)
        self.assertEqual(parsed["devices"][0]["hostname"], CLEAN_ROUTER_TEXT)
        self.assertIn(CLEAN_ROUTER_TEXT, parsed["errors"][0])
        self.assertEqual(result["devices"][0]["hostname"], BAD_ROUTER_TEXT)

    def test_notify_sanitizes_title_and_message(self) -> None:
        with mock.patch.object(
            router.shutil, "which", return_value="/usr/bin/notify-send"
        ), mock.patch.object(router.subprocess, "Popen") as popen_mock:
            router.notify(BAD_ROUTER_TEXT, f"IP: {BAD_ROUTER_TEXT}")
        args = popen_mock.call_args.args[0]
        self.assertEqual(args[0], "notify-send")
        self.assertIn("Málaga", args[1])
        self.assertIn("Málaga", args[2])
        assert_no_terminal_controls(self, args[1])
        assert_no_terminal_controls(self, args[2])


class LogoutAndLockoutTests(unittest.TestCase):
    def test_logout_uses_csrf_token_and_handles_failures(self) -> None:
        opener = RecordingOpener(
            [
                FakeResponse(body="\ufeffabcdef0123"),
                FakeResponse(body="ok"),
            ]
        )
        self.assertTrue(router.logout(opener, "https://192.168.100.1"))
        self.assertEqual(len(opener.requests), 2)
        first, second = opener.requests
        self.assertIn("GetRandToken.asp", first.full_url)
        self.assertIn("logout.cgi", second.full_url)
        self.assertEqual(second.get_method(), "POST")
        self.assertIn(b"x.X_HW_Token=abcdef0123", second.data)

        bad_token = RecordingOpener([FakeResponse(body="not-hex")])
        self.assertFalse(router.logout(bad_token, "https://192.168.100.1"))
        self.assertEqual(len(bad_token.requests), 1)

        down = RecordingOpener([ConnectionError("down")])
        self.assertFalse(router.logout(down, "https://192.168.100.1"))

    def test_login_rejects_without_retry_on_lockout(self) -> None:
        opener = RecordingOpener(
            [
                FakeResponse(body="token123"),
                FakeResponse(body=""),
                FakeResponse(
                    body="<html>var FailStat=1; var LockLeftTime=60; "
                    "var LoginTimes=3; var errloginlockNum=3;</html>"
                ),
            ]
        )
        cj = router.http.cookiejar.CookieJar()
        # A stale session cookie from before re-login must not mask rejection.
        cj.set_cookie(
            router.http.cookiejar.Cookie(
                version=0,
                name="CookieHttps",
                value="body:Language:english:sid=old",
                port=None,
                port_specified=False,
                domain="192.168.100.1",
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
        with self.assertRaises(router.LoginFailedError) as ctx:
            router.login(opener, cj, "https://192.168.100.1", "admin", "wrong")
        self.assertIn("Not retrying", str(ctx.exception))
        self.assertEqual(len(opener.requests), 3)
        self.assertFalse(router.has_session_cookie(cj))

    def test_re_enable_wan_stops_after_login_lockout(self) -> None:
        set_calls: list[bool] = []

        def fake_set(opener: object, base: str, domain: str, enabled: bool) -> None:
            set_calls.append(enabled)
            raise RuntimeError("session expired")

        login_mock = mock.MagicMock(side_effect=router.LoginFailedError("locked"))
        with mock.patch.object(router, "set_wan_enable", side_effect=fake_set), \
                mock.patch.object(router, "login", login_mock), \
                mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="ERROR"):
            with self.assertRaisesRegex(RuntimeError, "CRITICAL.*re-login failed"):
                router.re_enable_wan(
                    object(), object(), "https://192.168.100.1", "admin", "pw", "WANPPPConnection.1"
                )
        self.assertEqual(set_calls, [True])
        login_mock.assert_called_once()

    def test_readonly_wrapper_logs_out_even_when_collector_fails(self) -> None:
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_session_model") as verify_mock, \
                mock.patch.object(router, "logout") as logout_mock, \
                mock.patch.object(router, "collect_router_status", side_effect=RuntimeError("boom")):
            with self.assertRaises(RuntimeError):
                router.show_router_status("https://192.168.100.1", "admin", "pw")
        verify_mock.assert_called_once()
        logout_mock.assert_called_once()

    def test_readonly_wrapper_rejects_unsupported_model_and_logs_out(self) -> None:
        model_error = router.UnsupportedRouterModelError(
            "Unsupported router model 'HG8245H'; this helper supports only Huawei HG8145V5."
        )
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_session_model", side_effect=model_error), \
                mock.patch.object(router, "logout") as logout_mock, \
                mock.patch.object(router, "collect_router_status") as collector_mock:
            with self.assertRaises(router.UnsupportedRouterModelError):
                router.show_router_status("https://192.168.100.1", "admin", "pw")
        collector_mock.assert_not_called()
        logout_mock.assert_called_once()


class RouterSessionRecoveryTests(unittest.TestCase):
    def _session(self) -> object:
        return router.RouterReadSession(
            object(),
            router.http.cookiejar.CookieJar(),
            "https://192.168.100.1",
            "admin",
            "pw",
        )

    def test_fetch_router_page_classifies_session_errors(self) -> None:
        base = "https://192.168.100.1"
        forbidden = urllib.error.HTTPError(base, 403, "Forbidden", {}, None)
        with self.assertRaisesRegex(router.RouterSessionError, "HTTP 403 Forbidden"):
            router.fetch_router_page(RecordingOpener([forbidden]), base, "/page")
        forbidden.close()
        login_body = '<form action="/login.cgi"><input name="UserName"></form>'
        with self.assertRaisesRegex(router.RouterSessionError, "login page"):
            router.fetch_router_page(
                RecordingOpener([FakeResponse(body=login_body)]), base, "/page"
            )
        with self.assertRaises(RuntimeError) as ctx:
            router.fetch_router_page(
                RecordingOpener([FakeResponse(body="error", status=500)]), base, "/page"
            )
        self.assertNotIsInstance(ctx.exception, router.RouterSessionError)
        self.assertEqual(
            router.fetch_router_page(
                RecordingOpener([FakeResponse(body="<html>ok</html>")]), base, "/page"
            ),
            "<html>ok</html>",
        )

    def test_looks_like_login_page_ignores_regular_pages(self) -> None:
        self.assertTrue(router.looks_like_login_page('<input name="UserName">'))
        self.assertTrue(router.looks_like_login_page('<form action="/login.cgi">'))
        self.assertTrue(router.looks_like_login_page("var errloginlockNum=3;"))
        self.assertFalse(
            router.looks_like_login_page(
                '<script src="/js/login.cgi.js"></script>'
                '<form action="/html/bbsp/wan/set.cgi"><input name="x"></form>'
            )
        )

    def test_session_paces_sequential_requests(self) -> None:
        session = self._session()
        with mock.patch.object(router.time, "monotonic", side_effect=[10.0, 10.1]), \
                mock.patch.object(router.time, "sleep") as sleep_mock, \
                mock.patch.object(router, "fetch_router_page", side_effect=["one", "two"]):
            self.assertEqual(session.fetch_page("/one"), "one")
            self.assertEqual(session.fetch_page("/two"), "two")
        sleep_mock.assert_called_once()
        self.assertAlmostEqual(
            sleep_mock.call_args.args[0],
            router.READONLY_REQUEST_PACE_SECONDS - 0.1,
        )

    def test_session_recovers_once_from_replaced_session(self) -> None:
        session = self._session()
        attempts: list[str] = []

        def fake_fetch(opener: object, base: str, path: str, referer: str = "") -> str:
            attempts.append(path)
            if len(attempts) == 1:
                raise router.RouterSessionError("HTTP 403 Forbidden")
            return "<html>recovered</html>"

        with mock.patch.object(router, "fetch_router_page", side_effect=fake_fetch), \
                mock.patch.object(router, "login") as login_mock, \
                mock.patch.object(router.time, "sleep") as sleep_mock, \
                self.assertLogs(router.logger, level="WARNING"):
            body = session.fetch_page("/page")
        self.assertEqual(body, "<html>recovered</html>")
        self.assertEqual(attempts, ["/page", "/page"])
        login_mock.assert_called_once()
        self.assertIn(mock.call(router.READONLY_SESSION_RETRY_DELAY_SECONDS), sleep_mock.call_args_list)

    def test_session_blocks_after_second_session_failure(self) -> None:
        session = self._session()
        with mock.patch.object(
            router,
            "fetch_router_page",
            side_effect=[
                router.RouterSessionError("HTTP 403 Forbidden"),
                router.RouterSessionError("login page returned (session expired)"),
            ],
        ) as fetch_mock, mock.patch.object(router, "login") as login_mock, \
                mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="WARNING"):
            with self.assertRaisesRegex(
                router.RouterSessionError,
                "replaced or temporarily busy.*close other router admin sessions",
            ):
                session.fetch_page("/page")
            with self.assertRaisesRegex(router.RouterSessionError, "replaced or temporarily busy"):
                session.fetch_page("/other")
        self.assertEqual(fetch_mock.call_count, 2)
        login_mock.assert_called_once()

    def test_session_reports_busy_when_relogin_is_rejected(self) -> None:
        session = self._session()
        with mock.patch.object(
            router,
            "fetch_router_page",
            side_effect=router.RouterSessionError("HTTP 403 Forbidden"),
        ) as fetch_mock, mock.patch.object(
            router,
            "login",
            side_effect=router.LoginFailedError("Login failed: locked; not retrying"),
        ) as login_mock, mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="WARNING"):
            with self.assertRaisesRegex(
                router.RouterSessionError,
                "replaced or temporarily busy.*Login failed",
            ):
                session.fetch_page("/page")
        fetch_mock.assert_called_once()
        login_mock.assert_called_once()

    def test_status_collector_dedupes_blocked_session_error(self) -> None:
        class BlockedSession:
            def fetch_page(self, path: str, referer: str = "/index.asp") -> str:
                raise router.RouterSessionError(
                    "Router web session was replaced or temporarily busy (HTTP 403); "
                    "close other router admin sessions/commands and retry."
                )

        report = router.collect_router_status(BlockedSession())
        self.assertEqual(len(report["errors"]), 1)
        self.assertIn("replaced or temporarily busy", report["errors"][0])
        self.assertEqual(report["device"], {})
        self.assertEqual(report["wifi"], [])
        self.assertEqual(report["devices"], [])


class InteractiveMenuTests(StateDirTestCase):
    def _run_menu(
        self,
        choices: list[str],
        *,
        old_ip: str | None = "203.0.113.55",
        device_info: dict[str, object] | None = None,
    ) -> tuple[int, str]:
        out = io.StringIO()
        with mock.patch.object(router, "read_menu_key", side_effect=choices), \
                mock.patch.object(router, "wait_for_enter"), \
                mock.patch.object(router, "clear_screen"), \
                contextlib.redirect_stdout(out):
            rc = router.run_interactive_menu(
                base="https://192.168.100.1",
                username="admin",
                password="pw",
                timeout=180,
                retries=0,
                history_size=5,
                exclude_filters=(),
                wan_domain=None,
                old_ip=old_ip,
                device_info=device_info,
            )
        return rc, out.getvalue()

    def test_menu_only_accepts_numbers(self) -> None:
        with mock.patch.object(router, "show_router_status", return_value={}) as status_mock, \
                mock.patch.object(router, "run_attempts", return_value=(True, None, 0.1)), \
                self.assertLogs(router.logger, level="ERROR") as logs:
            rc, output = self._run_menu(["status", "q", "3", "0"])
        self.assertEqual(rc, 0)
        status_mock.assert_called_once_with("https://192.168.100.1", "admin", "pw")
        self.assertIn("Fetching router status", output)
        self.assertIn("DRY RUN COMPLETE", output)
        self.assertTrue(any("Invalid choice: status" in line for line in logs.output))
        self.assertTrue(any("Invalid choice: q" in line for line in logs.output))

    def test_menu_actions_wait_for_enter_before_returning_home(self) -> None:
        with mock.patch.object(router, "show_router_status", return_value={}) as status_mock, \
                mock.patch.object(router, "run_attempts", return_value=(True, None, 0.1)):
            rc, _ = self._run_menu(["3", "0"])
        self.assertEqual(rc, 0)
        status_mock.assert_called_once()

    def test_menu_arrows_move_cursor_and_enter_runs_selection(self) -> None:
        with mock.patch.object(router, "show_router_status", return_value={}) as status_mock, \
                mock.patch.object(router, "run_attempts", return_value=(True, None, 0.1)):
            rc, output = self._run_menu(["down"] * 2 + ["enter", "0"])
        self.assertEqual(rc, 0)
        status_mock.assert_called_once()
        self.assertIn("› 3 Status / dry run", output)

    def test_menu_starts_with_cursor_on_first_option(self) -> None:
        rc, output = self._run_menu(["0"])
        self.assertEqual(rc, 0)
        self.assertIn("› 1 WAN reconnect", output)

    def test_menu_enter_without_selection_shows_hint_instead_of_exiting(self) -> None:
        rc, output = self._run_menu(["escape", "enter", "0"])
        self.assertEqual(rc, 0)
        self.assertIn("Use arrows to highlight an option", output)

    def test_menu_reports_real_action_time(self) -> None:
        with mock.patch.object(router, "show_router_status", return_value={}), \
                mock.patch.object(router, "run_attempts", return_value=(True, None, 0.1)):
            rc, output = self._run_menu(["3", "0"])
        self.assertEqual(rc, 0)
        self.assertRegex(output, r"Done in (?:<1s|\d+s)")

    def test_format_menu_lines_highlights_and_shows_action_times(self) -> None:
        lines = router.format_menu_lines("1", {"wan": 17.5, "reboot": 64.3})
        text = "\n".join(lines)
        self.assertIn("› 1 WAN reconnect · 17s", text)
        self.assertIn("2 Reboot · 64s", text)
        self.assertNotRegex(text, r"\d+\.\d+s")
        self.assertTrue(all(len(line) <= 80 for line in lines))
        fallback = "\n".join(router.format_menu_lines())
        self.assertIn("1 WAN reconnect · ~15-25s", fallback)
        self.assertIn("2 Reboot · ~60-120s", fallback)

    def test_last_action_durations_reads_latest_history(self) -> None:
        write_private(
            self.history,
            "2026-12-20 00:00:00  1.1.1.1 -> 2.2.2.2  (wan, 21.0s)\n"
            "2026-12-21 00:00:00  2.2.2.2 -> 3.3.3.3  (reboot, 64.3s)\n"
            "2026-12-22 00:00:00  3.3.3.3 -> 4.4.4.4  (wan, 17.5s)\n"
            "malformed history line\n",
        )
        self.assertEqual(
            router.last_action_durations(), {"wan": 17.5, "reboot": 64.3}
        )

    def test_format_duration_and_elapsed_clock(self) -> None:
        self.assertEqual(router.format_duration(0.01), "<1s")
        self.assertEqual(router.format_duration(17.46), "17s")
        self.assertEqual(router.format_duration(31.0), "31s")
        self.assertEqual(router.format_history_duration("64.3s"), "64s")
        self.assertEqual(router.format_history_duration("<0.1s"), "<1s")
        self.assertEqual(router.format_elapsed_clock(65), "01:05")
        self.assertEqual(router.format_elapsed_clock(3661), "1:01:01")

    def test_read_menu_key_parses_arrows_enter_and_text(self) -> None:
        def parse(chars: list[str]) -> str:
            fake_stdin = mock.MagicMock()
            fake_stdin.isatty.return_value = True
            fake_stdin.fileno.return_value = 5
            with mock.patch.object(router.sys, "stdin", fake_stdin), \
                    mock.patch.object(router.termios, "tcgetattr", return_value=["old"]), \
                    mock.patch.object(router.termios, "tcsetattr") as set_mock, \
                    mock.patch.object(router.tty, "setcbreak") as cbreak_mock, \
                    mock.patch.object(
                        router.select, "select", return_value=([5], [], [])
                    ), \
                    mock.patch.object(
                        router.os,
                        "read",
                        side_effect=[char.encode("utf-8") for char in chars],
                    ):
                result = router.read_menu_key()
            cbreak_mock.assert_called_once_with(5, router.termios.TCSANOW)
            set_mock.assert_called_once_with(5, router.termios.TCSADRAIN, ["old"])
            return result

        self.assertEqual(parse(["\x1b", "[", "A"]), "up")
        self.assertEqual(parse(["\x1b", "[", "B"]), "down")
        self.assertEqual(parse(["\x1b", "O", "D"]), "left")
        self.assertEqual(parse(["\r"]), "enter")
        self.assertEqual(parse(["6"]), "6")

    def test_read_menu_key_lone_escape_times_out(self) -> None:
        fake_stdin = mock.MagicMock()
        fake_stdin.isatty.return_value = True
        fake_stdin.fileno.return_value = 5
        with mock.patch.object(router.sys, "stdin", fake_stdin), \
                mock.patch.object(router.termios, "tcgetattr", return_value=["old"]), \
                mock.patch.object(router.termios, "tcsetattr"), \
                mock.patch.object(router.tty, "setcbreak"), \
                mock.patch.object(router.select, "select", return_value=([], [], [])), \
                mock.patch.object(router.os, "read", side_effect=[b"\x1b"]):
            self.assertEqual(router.read_menu_key(), "escape")

    def test_menu_pauses_then_clears_after_action(self) -> None:
        out = io.StringIO()
        with mock.patch.object(router, "read_menu_key", side_effect=["3", "0"]), \
                mock.patch.object(router, "show_router_status", return_value={}), \
                mock.patch.object(router, "run_attempts", return_value=(True, None, 0.1)), \
                mock.patch.object(router, "wait_for_enter") as wait_mock, \
                mock.patch.object(router, "clear_screen") as clear_mock, \
                contextlib.redirect_stdout(out):
            rc = router.run_interactive_menu(
                base="https://192.168.100.1",
                username="admin",
                password="pw",
                timeout=180,
                retries=0,
                history_size=5,
                exclude_filters=(),
                wan_domain=None,
                old_ip="203.0.113.55",
            )
        self.assertEqual(rc, 0)
        wait_mock.assert_called_once_with()
        clear_mock.assert_called_once_with()

    def test_menu_exit_does_not_pause_or_clear(self) -> None:
        with mock.patch.object(router, "read_menu_key", side_effect=["0"]), \
                mock.patch.object(router, "wait_for_enter") as wait_mock, \
                mock.patch.object(router, "clear_screen") as clear_mock, \
                contextlib.redirect_stdout(io.StringIO()):
            rc = router.run_interactive_menu(
                base="https://192.168.100.1",
                username="admin",
                password="pw",
                timeout=180,
                retries=0,
                history_size=5,
                exclude_filters=(),
                wan_domain=None,
                old_ip="203.0.113.55",
            )
        self.assertEqual(rc, 0)
        wait_mock.assert_not_called()
        clear_mock.assert_not_called()

    def test_menu_check_ip_is_readonly_and_updates_header(self) -> None:
        with mock.patch.object(
            router, "get_public_ip", return_value=("203.0.113.77", "https://2ip.io/")
        ), mock.patch.object(router, "check_latency_ms", return_value=("1.1.1.1", 12.3)), \
                mock.patch.object(router, "show_ip_history") as history_mock, \
                mock.patch.object(router, "acquire_lock") as lock_mock:
            rc, output = self._run_menu(["4", "0"])
        self.assertEqual(rc, 0)
        lock_mock.assert_not_called()
        history_mock.assert_called_once_with(10, current_ip="203.0.113.77")
        self.assertIn("Public IP : 203.0.113.77", output)
        self.assertIn("Latency   : 12.3 ms (1.1.1.1)", output)
        self.assertIn("\n  Huawei HG8145V5 · 203.0.113.77\n", output)
        self.assertNotIn(" · checked ", output)

    def test_menu_acquires_lock_only_for_rotation_action(self) -> None:
        handle = mock.MagicMock()
        with mock.patch.object(router, "acquire_lock", return_value=handle) as lock_mock, \
                mock.patch.object(router, "release_lock") as release_mock, \
                mock.patch.object(
                    router,
                    "run_attempts",
                    return_value=(True, "203.0.113.99", 2.5),
                ) as attempts_mock, \
                mock.patch.object(router, "check_latency_ms", return_value=None), \
                mock.patch.object(router, "confirm_action", return_value=True) as confirm_mock, \
                mock.patch.object(router, "notify") as notify_mock:
            rc, output = self._run_menu(["1", "0"])
        self.assertEqual(rc, 0)
        confirm_mock.assert_called_once_with("Reconnect WAN now?")
        lock_mock.assert_called_once()
        release_mock.assert_called_once_with(handle)
        attempts_mock.assert_called_once()
        self.assertEqual(attempts_mock.call_args.kwargs["mode"], "wan")
        self.assertFalse(attempts_mock.call_args.kwargs["dry_run"])
        self.assertIn("SUCCESS! Public IP Changed", output)
        self.assertIn("1 WAN reconnect · 2s", output)
        self.assertIn("Done in", output)
        notify_mock.assert_called_once()

    def test_menu_status_dry_run_skips_lock(self) -> None:
        with mock.patch.object(router, "show_router_status", return_value={}) as status_mock, \
                mock.patch.object(router, "acquire_lock") as lock_mock, \
                mock.patch.object(router, "release_lock"), \
                mock.patch.object(
                    router,
                    "run_attempts",
                    return_value=(True, None, 0.2),
                ) as attempts_mock:
            rc, output = self._run_menu(["3", "0"])
        self.assertEqual(rc, 0)
        status_mock.assert_called_once()
        lock_mock.assert_not_called()
        self.assertTrue(attempts_mock.call_args.kwargs["dry_run"])
        self.assertIn("DRY RUN COMPLETE", output)

    def test_menu_lock_contention_returns_to_menu(self) -> None:
        with mock.patch.object(
            router,
            "acquire_lock",
            side_effect=RuntimeError("Another instance is already running"),
        ), mock.patch.object(router, "release_lock") as release_mock, \
                mock.patch.object(router, "confirm_action", return_value=True), \
                mock.patch.object(router, "run_attempts") as attempts_mock, \
                self.assertLogs(router.logger, level="ERROR"):
            rc, output = self._run_menu(["1", "0"])
        self.assertEqual(rc, 0)
        release_mock.assert_called_once_with(None)
        attempts_mock.assert_not_called()
        self.assertIn("FAILED: Another instance is already running", output)

    def test_menu_wan_reconnect_asks_for_confirmation_and_can_cancel(self) -> None:
        with mock.patch.object(router, "confirm_action", return_value=False) as confirm_mock, \
                mock.patch.object(router, "acquire_lock") as lock_mock, \
                mock.patch.object(router, "run_attempts") as attempts_mock:
            rc, output = self._run_menu(["1", "0"])
        self.assertEqual(rc, 0)
        confirm_mock.assert_called_once_with("Reconnect WAN now?")
        lock_mock.assert_not_called()
        attempts_mock.assert_not_called()
        self.assertIn("WAN reconnect will briefly drop the internet connection", output)
        self.assertNotIn("Reconnecting WAN", output)

    def test_main_does_not_hold_lock_while_menu_idles(self) -> None:
        def fake_setting(values: dict[str, str], key: str, default: str | None = None):
            return {"ROUTER_USER": "admin", "ROUTER_PASS": "pw"}.get(key, default)

        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging") as logging_mock, \
                mock.patch.object(
                    router, "load_cached_public_ip", return_value="203.0.113.55"
                ) as cache_mock, \
                mock.patch.object(router, "get_public_ip") as ip_mock, \
                mock.patch.object(router, "fetch_router_device_info") as device_mock, \
                mock.patch.object(router, "run_interactive_menu", return_value=0) as menu_mock, \
                mock.patch.object(router, "acquire_lock") as lock_mock, \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py"]), \
                mock.patch.object(sys.stdin, "isatty", return_value=True):
            rc = router.main()
        self.assertEqual(rc, 0)
        lock_mock.assert_not_called()
        cache_mock.assert_called_once_with(router.DEFAULT_LOG_FILE)
        ip_mock.assert_not_called()
        device_mock.assert_not_called()
        self.assertIsNone(logging_mock.call_args.kwargs["console_level"])
        menu_mock.assert_called_once()
        self.assertEqual(menu_mock.call_args.kwargs["old_ip"], "203.0.113.55")
        self.assertIsNone(menu_mock.call_args.kwargs["device_info"])

    def test_main_interactive_uses_cached_ip_without_network_calls(self) -> None:
        def fake_setting(values: dict[str, str], key: str, default: str | None = None):
            return {"ROUTER_USER": "admin", "ROUTER_PASS": "pw"}.get(key, default)

        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging"), \
                mock.patch.object(
                    router, "load_cached_public_ip", return_value="198.51.100.7"
                ) as cache_mock, \
                mock.patch.object(router, "get_public_ip") as ip_mock, \
                mock.patch.object(router, "fetch_router_device_info") as device_mock, \
                mock.patch.object(router, "run_interactive_menu", return_value=0) as menu_mock, \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py", "--log-file", "/tmp/custom.log"]), \
                mock.patch.object(sys.stdin, "isatty", return_value=True):
            rc = router.main()
        self.assertEqual(rc, 0)
        cache_mock.assert_called_once_with("/tmp/custom.log")
        ip_mock.assert_not_called()
        device_mock.assert_not_called()
        self.assertEqual(menu_mock.call_args.kwargs["old_ip"], "198.51.100.7")
        self.assertIsNone(menu_mock.call_args.kwargs["device_info"])

    def test_main_interactive_starts_when_no_cached_ip_exists(self) -> None:
        def fake_setting(values: dict[str, str], key: str, default: str | None = None):
            return {"ROUTER_USER": "admin", "ROUTER_PASS": "pw"}.get(key, default)

        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging"), \
                mock.patch.object(router, "load_cached_public_ip", return_value=None), \
                mock.patch.object(router, "get_public_ip") as ip_mock, \
                mock.patch.object(router, "fetch_router_device_info") as device_mock, \
                mock.patch.object(router, "run_interactive_menu", return_value=0) as menu_mock, \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py"]), \
                mock.patch.object(sys.stdin, "isatty", return_value=True):
            rc = router.main()
        self.assertEqual(rc, 0)
        ip_mock.assert_not_called()
        device_mock.assert_not_called()
        self.assertIsNone(menu_mock.call_args.kwargs["old_ip"])
        self.assertIsNone(menu_mock.call_args.kwargs["device_info"])

    def test_menu_shows_single_line_cached_header(self) -> None:
        now = time.time()
        changed_ts = time.strftime(
            "%Y-%m-%d %H:%M:%S", time.localtime(now - 600)
        )
        write_private(
            self.history,
            f"{changed_ts}  198.51.100.1 -> 203.0.113.55  (wan, 17s)\n",
        )
        with mock.patch.object(router, "show_router_status", return_value={}):
            rc, output = self._run_menu(["0"])
        self.assertEqual(rc, 0)
        self.assertRegex(
            output,
            r"\n  Huawei HG8145V5 · 203\.0\.113\.55 · (?:9m 59s|10m 0s)\n",
        )
        self.assertNotIn("Checked", output)
        self.assertNotIn("Changed ", output)
        self.assertNotIn("Uptime ", output)
        self.assertNotIn("Boot ", output)
        self.assertNotIn("+----", output)
        self.assertNotIn("====", output)
        self.assertLessEqual(len(output.strip().splitlines()), 8)

    def test_menu_ip_includes_history_with_current_ip_highlight(self) -> None:
        with mock.patch.object(
            router, "get_public_ip", return_value=("203.0.113.55", "https://2ip.io/")
        ), mock.patch.object(router, "check_latency_ms", return_value=None), \
                mock.patch.object(router, "show_ip_history") as history_mock:
            rc, output = self._run_menu(["4", "0"])
        self.assertEqual(rc, 0)
        history_mock.assert_called_once_with(10, current_ip="203.0.113.55")
        self.assertIn("Public IP : 203.0.113.55", output)

    def test_menu_view_failure_sanitizes_router_error_text(self) -> None:
        with mock.patch.object(
            router, "show_router_status", side_effect=RuntimeError(BAD_ROUTER_TEXT)
        ), mock.patch.object(router, "run_attempts") as attempts_mock, \
                self.assertLogs(router.logger, level="ERROR") as logs:
            rc, output = self._run_menu(["3", "0"])
        attempts_mock.assert_not_called()
        self.assertEqual(rc, 0)
        rendered_logs = "\n".join(logs.output)
        assert_no_terminal_controls(self, output)
        assert_no_terminal_controls(self, rendered_logs)
        self.assertIn("Málaga", output)
        self.assertIn("Málaga", rendered_logs)
        self.assertNotIn("owned-title", output)
        self.assertNotIn("evil.invalid", rendered_logs)

    def test_menu_view_failure_is_visible(self) -> None:
        with mock.patch.object(router, "show_router_status", side_effect=RuntimeError("boom")), \
                mock.patch.object(router, "run_attempts") as attempts_mock, \
                self.assertLogs(router.logger, level="ERROR"):
            rc, output = self._run_menu(["3", "0"])
        self.assertEqual(rc, 0)
        attempts_mock.assert_not_called()
        self.assertIn("FAILED: boom", output)

    def test_read_key_skips_whitespace_before_key(self) -> None:
        fake_stdin = mock.MagicMock()
        fake_stdin.isatty.return_value = True
        fake_stdin.fileno.return_value = 5
        fake_stdin.read.side_effect = ["\n", "\r", "7"]
        out = io.StringIO()
        with mock.patch.object(router.sys, "stdin", fake_stdin), \
                mock.patch.object(router.termios, "tcgetattr", return_value=["old"]), \
                mock.patch.object(router.termios, "tcsetattr") as set_mock, \
                mock.patch.object(router.tty, "setcbreak") as cbreak_mock, \
                contextlib.redirect_stdout(out):
            self.assertEqual(router.read_key("Choose: ", skip_whitespace=True), "7")
        set_mock.assert_called_once_with(5, router.termios.TCSADRAIN, ["old"])
        cbreak_mock.assert_called_once_with(5, router.termios.TCSANOW)
        self.assertEqual(out.getvalue(), "Choose: 7\n")

    def test_release_lock_unlocks_and_closes_handle(self) -> None:
        handle = mock.MagicMock()
        handle.fileno.return_value = 42
        with mock.patch.object(router.fcntl, "flock") as flock_mock:
            router.release_lock(handle)
        flock_mock.assert_called_once_with(42, router.fcntl.LOCK_UN)
        handle.close.assert_called_once()

    def test_read_key_uses_cbreak_single_key_input(self) -> None:
        fake_stdin = mock.MagicMock()
        fake_stdin.isatty.return_value = True
        fake_stdin.fileno.return_value = 5
        fake_stdin.read.return_value = "7"
        old_attrs = ["old-attrs"]
        out = io.StringIO()
        with mock.patch.object(router.sys, "stdin", fake_stdin), \
                mock.patch.object(router.termios, "tcgetattr", return_value=old_attrs) as get_mock, \
                mock.patch.object(router.termios, "tcsetattr") as set_mock, \
                mock.patch.object(router.tty, "setcbreak") as cbreak_mock, \
                contextlib.redirect_stdout(out):
            self.assertEqual(router.read_key("Choose: "), "7")
        get_mock.assert_called_once_with(5)
        cbreak_mock.assert_called_once_with(5, router.termios.TCSANOW)
        set_mock.assert_called_once_with(5, router.termios.TCSADRAIN, old_attrs)
        self.assertEqual(out.getvalue(), "Choose: 7\n")

    def test_confirm_action_reads_single_key(self) -> None:
        with mock.patch.object(router, "read_key", return_value="y") as read_mock:
            self.assertTrue(router.confirm_action("Proceed?"))
        read_mock.assert_called_once_with("Proceed? [y/N]: ")
        with mock.patch.object(router, "read_key", return_value="n"):
            self.assertFalse(router.confirm_action("Proceed?"))

    def test_wait_for_enter_reads_line_and_prompts(self) -> None:
        fake_stdin = mock.MagicMock()
        fake_stdin.readline.return_value = "\n"
        out = io.StringIO()
        with mock.patch.object(router.sys, "stdin", fake_stdin), \
                contextlib.redirect_stdout(out):
            router.wait_for_enter()
        fake_stdin.readline.assert_called_once_with()
        self.assertIn("Press Enter to return home", out.getvalue())

    def test_clear_screen_only_writes_escape_on_tty(self) -> None:
        class FakeTTY(io.StringIO):
            def isatty(self) -> bool:
                return True

        tty = FakeTTY()
        with mock.patch.object(router.sys, "stdout", tty), \
                mock.patch.dict(router.os.environ, {"TERM": "xterm-256color"}):
            router.clear_screen()
        self.assertEqual(tty.getvalue(), "\033[H\033[2J")

        plain = io.StringIO()
        with mock.patch.object(router.sys, "stdout", plain):
            router.clear_screen()
        self.assertEqual(plain.getvalue(), "")


class SessionAndRecoveryTests(unittest.TestCase):
    def test_session_still_valid_detects_login_page(self) -> None:
        auth = FakeResponse(body="<html><frameset id='main'></frameset></html>")
        login = FakeResponse(body='<form action="/login.cgi"><input name="UserName"></form>')
        root_redirect = FakeResponse(body="ok", url="https://192.168.100.1/")
        server_error = FakeResponse(body="error", status=500)
        self.assertTrue(router.session_still_valid(FakeOpener(auth), "https://192.168.100.1"))
        self.assertFalse(router.session_still_valid(FakeOpener(login), "https://192.168.100.1"))
        self.assertFalse(router.session_still_valid(FakeOpener(root_redirect), "https://192.168.100.1"))
        self.assertFalse(router.session_still_valid(FakeOpener(server_error), "https://192.168.100.1"))
        self.assertFalse(
            router.session_still_valid(
                FakeOpener(ConnectionError("down")), "https://192.168.100.1"
            )
        )

    def test_re_enable_wan_retries_with_relogin(self) -> None:
        calls: list[bool] = []

        def fake_set(opener: object, base: str, domain: str, enabled: bool) -> None:
            calls.append(enabled)
            if len(calls) == 1:
                raise RuntimeError("session expired")

        with mock.patch.object(router, "set_wan_enable", side_effect=fake_set), \
                mock.patch.object(router, "login") as login_mock, \
                mock.patch.object(router.time, "sleep") as sleep_mock, \
                self.assertLogs(router.logger, level="ERROR"):
            router.re_enable_wan(
                object(), object(), "https://192.168.100.1", "admin", "pw", "WANPPPConnection.1"
            )
        self.assertEqual(calls, [True, True])
        login_mock.assert_called_once()
        sleep_mock.assert_called_once_with(1.0)

    def test_re_enable_wan_failure_raises_critical_error(self) -> None:
        with mock.patch.object(
            router, "set_wan_enable", side_effect=RuntimeError("router down")
        ), mock.patch.object(router, "login"), \
                mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="ERROR"):
            with self.assertRaisesRegex(RuntimeError, "CRITICAL.*WANPPPConnection.1"):
                router.re_enable_wan(
                    object(), object(), "https://192.168.100.1", "admin", "pw", "WANPPPConnection.1"
                )


    def test_reconnect_wan_success_cycles_enable_flag(self) -> None:
        opener, jar = object(), object()
        with mock.patch.object(router, "set_wan_enable") as set_mock, \
                mock.patch.object(router, "re_enable_wan") as reenable_mock, \
                mock.patch.object(router.time, "sleep") as sleep_mock:
            router.reconnect_wan(
                opener,
                jar,
                "https://192.168.100.1",
                "admin",
                "pw",
                "WANPPPConnection.1",
            )
        set_mock.assert_called_once_with(
            opener, "https://192.168.100.1", "WANPPPConnection.1", enabled=False
        )
        reenable_mock.assert_called_once_with(
            opener,
            jar,
            "https://192.168.100.1",
            "admin",
            "pw",
            "WANPPPConnection.1",
        )
        sleep_mock.assert_called_once_with(2)

    def test_reconnect_wan_recovers_when_initial_disable_fails(self) -> None:
        calls: list[bool] = []

        def fake_set(
            opener: object, base: str, domain: str, enabled: bool
        ) -> None:
            calls.append(enabled)
            if not enabled:
                raise RuntimeError("initial disable failed")

        with mock.patch.object(router, "set_wan_enable", side_effect=fake_set), \
                mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="WARNING") as logs:
            router.reconnect_wan(
                object(),
                object(),
                "https://192.168.100.1",
                "admin",
                "pw",
                "WANPPPConnection.1",
            )
        self.assertEqual(calls, [False, True])
        rendered = "\n".join(logs.output)
        self.assertIn("initial disable failed", rendered)
        self.assertIn("re-enable", rendered)

    def test_reconnect_wan_raises_both_errors_when_recovery_fails(self) -> None:
        calls: list[bool] = []

        def fake_set(
            opener: object, base: str, domain: str, enabled: bool
        ) -> None:
            calls.append(enabled)
            if not enabled:
                raise RuntimeError("initial disable failed")
            raise RuntimeError("re-enable failed")

        with mock.patch.object(router, "set_wan_enable", side_effect=fake_set), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router.time, "sleep"), \
                self.assertLogs(router.logger, level="ERROR"):
            with self.assertRaises(RuntimeError) as raised:
                router.reconnect_wan(
                    object(),
                    object(),
                    "https://192.168.100.1",
                    "admin",
                    "pw",
                    "WANPPPConnection.1",
                )
        message = str(raised.exception)
        self.assertIn("initial disable failed", message)
        self.assertIn("re-enable failed", message)
        self.assertEqual(calls[0], False)
        self.assertIn(True, calls)

    def test_main_exits_zero_after_recovered_wan_disable_failure(self) -> None:
        def fake_setting(values: dict[str, str], key: str, default: str | None = None):
            return {"ROUTER_USER": "admin", "ROUTER_PASS": "pw"}.get(key, default)

        calls: list[tuple[str, bool]] = []

        def fake_set(
            opener: object, base: str, domain: str, enabled: bool
        ) -> None:
            calls.append((domain, enabled))
            if not enabled:
                raise RuntimeError("initial disable failed")

        opener = object()
        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging"), \
                mock.patch.object(router, "acquire_lock", return_value=object()), \
                mock.patch.object(router, "release_lock"), \
                mock.patch.object(
                    router,
                    "get_public_ip",
                    return_value=("203.0.113.55", "https://2ip.io/"),
                ), \
                mock.patch.object(router, "build_opener", return_value=(opener, object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(
                    router, "verify_router_model", return_value={"model": "HG8145V5"}
                ), \
                mock.patch.object(
                    router, "discover_pppoe_wan", return_value="WANPPPConnection.1"
                ), \
                mock.patch.object(router, "fetch_csrf_token", return_value="token"), \
                mock.patch.object(router, "set_wan_enable", side_effect=fake_set), \
                mock.patch.object(router, "logout"), \
                mock.patch.object(router, "close_router_connections"), \
                mock.patch.object(router.time, "sleep"), \
                mock.patch.object(
                    router.sys,
                    "argv",
                    ["WE_HG8145V5.py", "--mode", "wan", "--no-wait"],
                ), \
                mock.patch.object(router.sys.stdin, "isatty", return_value=False), \
                self.assertLogs(router.logger, level="WARNING") as logs:
            rc = router.main()
        self.assertEqual(rc, 0)
        self.assertEqual(
            calls,
            [("WANPPPConnection.1", False), ("WANPPPConnection.1", True)],
        )
        rendered = "\n".join(logs.output)
        self.assertIn("initial disable failed", rendered)
        self.assertIn("re-enable", rendered)


class KeepAliveHandlerTests(unittest.TestCase):
    def test_pool_reuses_one_connection_for_multiple_requests_and_closes(self) -> None:
        accepted: list[object] = []

        class EchoHandler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def do_GET(self) -> None:
                body = f"ok {self.path}".encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args) -> None:
                pass

        class CountingServer(http.server.ThreadingHTTPServer):
            def get_request(self):
                conn, addr = super().get_request()
                accepted.append(conn)
                return conn, addr

        server = CountingServer(("127.0.0.1", 0), EchoHandler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        handler = router.KeepAliveHTTPSHandler()
        host = f"127.0.0.1:{server.server_address[1]}"
        try:
            req1 = urllib.request.Request(f"http://{host}/one")
            req1.timeout = 5
            resp1 = handler.do_open(http.client.HTTPConnection, req1)
            self.assertEqual(resp1.status, 200)
            self.assertEqual(resp1.read(), b"ok /one")
            resp1.close()
            self.assertEqual(len(handler._connections), 1)

            req2 = urllib.request.Request(f"http://{host}/two")
            req2.timeout = 5
            resp2 = handler.do_open(http.client.HTTPConnection, req2)
            self.assertEqual(resp2.status, 200)
            self.assertEqual(resp2.read(), b"ok /two")
            resp2.close()
            self.assertEqual(len(accepted), 1)
            self.assertEqual(len(handler._connections), 1)

            handler.close()
            self.assertEqual(handler._connections, {})
            fake_connection = mock.MagicMock()
            handler._connections = {("example", 0): fake_connection}
            router.close_router_connections(types.SimpleNamespace(handlers=[handler]))
            fake_connection.close.assert_called_once()
            self.assertEqual(handler._connections, {})
        finally:
            handler.close()
            server.shutdown()
            thread.join(timeout=2)
            server.server_close()

    def test_build_opener_uses_keepalive_https_handler(self) -> None:
        import ssl

        with mock.patch.object(
            router, "router_ssl_context", return_value=ssl.create_default_context()
        ):
            opener, _ = router.build_opener()
        self.assertTrue(
            any(isinstance(handler, router.KeepAliveHTTPSHandler) for handler in opener.handlers)
        )
        self.assertTrue(
            any(isinstance(handler, router.HttpsOnlyRedirectHandler) for handler in opener.handlers)
        )
        router.close_router_connections(opener)


class LoggingSetupTests(StateDirTestCase):
    def _restore_logger(self) -> None:
        original_handlers = list(router.logger.handlers)
        original_propagate = router.logger.propagate

        def restore() -> None:
            for handler in list(router.logger.handlers):
                if handler not in original_handlers:
                    router.logger.removeHandler(handler)
                    try:
                        handler.close()
                    except Exception:
                        pass
            router.logger.handlers[:] = original_handlers
            router.logger.propagate = original_propagate

        self.addCleanup(restore)

    def test_interactive_console_suppression_keeps_file_log(self) -> None:
        self._restore_logger()
        log_path = self.state / "router.log"
        console = io.StringIO()
        router.setup_logging(str(log_path), stream=console, console_level=None)
        router.logger.info("file-only detail")
        for handler in router.logger.handlers:
            handler.flush()
        self.assertEqual(console.getvalue(), "")
        self.assertIn("file-only detail", log_path.read_text(encoding="utf-8"))
        self.assertEqual(stat.S_IMODE(log_path.stat().st_mode), 0o600)

        router.setup_logging(str(log_path), stream=console, console_level=logging.INFO)
        router.logger.info("console detail")
        self.assertIn("console detail", console.getvalue())
        self.assertIn("[INFO]", console.getvalue())


class ModelValidationTests(unittest.TestCase):
    MODEL_HTML = """
    function stDeviceInfo(domain,ModelName,HardwareVersion,SoftwareVersion){}
    new stDeviceInfo("InternetGatewayDevice.DeviceInfo","%s","26AD.A","V5R022C10S445");
    """

    def test_expected_model_error_matches_hg8145v5_only(self) -> None:
        self.assertIsNone(router.expected_model_error("HG8145V5"))
        self.assertIn("supports only Huawei HG8145V5", router.expected_model_error("HG8245H"))
        self.assertIn("unknown", router.expected_model_error(""))

    def test_verify_router_model_parses_and_rejects_other_models(self) -> None:
        with mock.patch.object(
            router, "fetch_router_page", return_value=self.MODEL_HTML % "HG8145V5"
        ):
            device = router.verify_router_model(object(), "https://192.168.100.1")
        self.assertEqual(device["model"], "HG8145V5")
        with mock.patch.object(
            router, "fetch_router_page", return_value=self.MODEL_HTML % "HG8245H"
        ):
            with self.assertRaises(router.UnsupportedRouterModelError):
                router.verify_router_model(object(), "https://192.168.100.1")

    def test_run_once_checks_model_before_any_change_and_logs_out(self) -> None:
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(
                    router,
                    "verify_router_model",
                    side_effect=router.UnsupportedRouterModelError("Unsupported router model"),
                ) as verify_mock, \
                mock.patch.object(router, "logout") as logout_mock, \
                mock.patch.object(router, "discover_pppoe_wan") as discover_mock, \
                mock.patch.object(router, "reconnect_wan") as reconnect_mock, \
                self.assertLogs(router.logger, level="INFO"):
            with self.assertRaises(router.UnsupportedRouterModelError):
                router.run_once(
                    base="https://192.168.100.1",
                    username="admin",
                    password="pw",
                    mode="wan",
                    dry_run=True,
                    no_wait=False,
                    timeout=30,
                    old_ip="203.0.113.1",
                )
        verify_mock.assert_called_once()
        logout_mock.assert_called_once()
        discover_mock.assert_not_called()
        reconnect_mock.assert_not_called()

    def test_fetch_router_device_info_logs_out_even_on_error(self) -> None:
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_router_model", return_value={"model": "HG8145V5"}), \
                mock.patch.object(router, "logout") as logout_mock:
            self.assertEqual(
                router.fetch_router_device_info("https://192.168.100.1", "admin", "pw"),
                {"model": "HG8145V5"},
            )
        logout_mock.assert_called_once()
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(
                    router, "verify_router_model", side_effect=RuntimeError("down")
                ), \
                mock.patch.object(router, "logout") as logout_mock:
            with self.assertRaises(RuntimeError):
                router.fetch_router_device_info("https://192.168.100.1", "admin", "pw")
        logout_mock.assert_called_once()

    def test_fetch_router_device_info_includes_wan_session_uptime(self) -> None:
        wan_html = """
        function WanPPPDynamic(domain,ConnectionStatus,ConnectionTrigger,LastConnectionError,IPAddress,Gateway,dnsstr,StaticRouteInfo,Uptime,PPPoEACName,ConnectionControl){}
        new WanPPPDynamic("InternetGatewayDevice.WANDevice.1.WANConnectionDevice.1.WANPPPConnection.1","Connected","AlwaysOn","ERROR_NONE","203.0.113.55","10.0.0.1","1.1.1.1","","3600","AC","4294967295");
        """
        with mock.patch.object(router, "build_opener", return_value=(object(), object())), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_router_model", return_value={"model": "HG8145V5"}), \
                mock.patch.object(router, "fetch_router_page", return_value=wan_html), \
                mock.patch.object(router, "logout"):
            info = router.fetch_router_device_info(
                "https://192.168.100.1", "admin", "pw", current_ip="203.0.113.55"
            )
        self.assertEqual(info["model"], "HG8145V5")
        self.assertEqual(info["ip_uptime_s"], 3600)
        self.assertEqual(info["ip_session_for_ip"], "203.0.113.55")

    def test_pppoe_session_uptime_prefers_matching_connected_row(self) -> None:
        wan = {
            "pppoe": [
                {"ip": "198.51.100.1", "status": "Connected", "uptime_s": 100},
                {"ip": "203.0.113.55", "status": "Connected", "uptime_s": 200},
            ]
        }
        self.assertEqual(router.pppoe_session_uptime(wan), 100)
        self.assertEqual(router.pppoe_session_uptime(wan, "203.0.113.55"), 200)
        self.assertEqual(
            router.pppoe_session_info(wan, "203.0.113.55"), (200, "203.0.113.55")
        )
        self.assertIsNone(router.pppoe_session_uptime(wan, "203.0.113.99"))
        self.assertIsNone(router.pppoe_session_uptime({}))


class DashboardFormattingTests(StateDirTestCase):
    def test_device_table_has_separate_columns_ellipsis_and_signal_quality(self) -> None:
        devices = [
            {
                "hostname": "very-long-hostname-that-needs-truncation",
                "ip": "192.168.100.5",
                "mac": "7c:76:68:8e:8e:bc",
                "connection": "WIFI",
                "interface": "SSID5",
                "status": "Online",
                "rssi_dbm": "-41",
                "rate_mbps": "390",
                "connected": "0:2",
            },
            {
                "hostname": "phone",
                "ip": "192.168.100.6",
                "mac": "7c:76:68:8e:8e:bd",
                "connection": "WIFI",
                "interface": "SSID1",
                "status": "Online",
                "rssi_dbm": "-72",
                "rate_mbps": "12",
                "connected": "0:5",
            },
        ]
        text = "\n".join(router.format_device_lines(devices))
        self.assertIn("IP", text)
        self.assertIn("Connection", text)
        self.assertIn("Port", text)
        self.assertIn("WIFI", text)
        self.assertIn("SSID5", text)
        self.assertIn("…", text)
        self.assertIn("-41 dBm (Excellent)", text)
        self.assertIn("-72 dBm (Weak)", text)
        self.assertIn("390 Mbps", text)
        self.assertIn("connected 0:2", text)

    def test_wifi_report_cards_and_client_counts(self) -> None:
        report = {
            "wifi": [
                {
                    "domain": "InternetGatewayDevice.LANDevice.1.WLANConfiguration.5",
                    "band": "5 GHz",
                    "enabled": True,
                    "channel": "36",
                    "standard": "11ac",
                    "security": "WPA2-PSK (AES)",
                    "hidden_ssid": True,
                    "wmm": True,
                    "auto_channel": True,
                    "max_clients": "32",
                    "transmit_power": "100",
                }
            ],
            "clients": [
                {
                    "hostname": "Workstation",
                    "ip": "192.168.100.3",
                    "mac": "24:95:2f:da:df:66",
                    "connection": "WIFI",
                    "interface": "SSID5",
                    "status": "Online",
                    "rssi_dbm": "-42",
                    "rate_mbps": "650",
                    "connected": "0:2",
                }
            ],
            "errors": [],
        }
        text = router.format_wifi_report(report)
        self.assertIn("5 GHz [on]", text)
        self.assertIn("Channel  : 36 (auto)", text)
        self.assertIn("Standard : 11ac", text)
        self.assertIn("Security : WPA2-PSK (AES)", text)
        self.assertIn("Features : hidden SSID, WMM", text)
        self.assertIn("Limits   : max clients 32 | TX power 100", text)
        self.assertIn("Clients  : 1", text)
        self.assertIn("Connected Wi-Fi clients: 1", text)
        self.assertIn("-42 dBm (Excellent)", text)
        self.assertIn("650 Mbps", text)

    def test_health_helpers(self) -> None:
        self.assertEqual(router.signal_quality("-45"), ("Excellent", "good"))
        self.assertEqual(router.signal_quality("-65"), ("Fair", "warn"))
        self.assertEqual(router.signal_quality("-75"), ("Weak", "bad"))
        self.assertIsNone(router.signal_quality("0"))
        self.assertIn("Good", router.format_optical_rx("-16.80"))
        self.assertIn("Weak", router.format_optical_rx("-29.00"))
        self.assertEqual(router.security_level("WPA2-PSK (AES)"), "good")
        self.assertEqual(router.security_level("WPA-PSK (TKIP)"), "warn")
        self.assertEqual(router.security_level("Open"), "bad")

    def test_history_table_highlights_current_ip_and_warns_when_missing(self) -> None:
        write_private(
            self.history,
            "2026-12-23 00:13:56  41.44.165.125 -> 156.215.110.206  (reboot, 64.3s)\n"
            "2026-12-23 01:10:05  156.215.110.206 -> 156.215.80.71  (wan, 17.5s)\n",
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(10, current_ip="156.215.80.71")
        text = out.getvalue()
        self.assertIn("Time", text)
        self.assertIn("Previous -> New IP", text)
        self.assertIn("reboot", text)
        self.assertIn("64s", text)
        self.assertIn("wan", text)
        self.assertIn("17s", text)
        self.assertNotRegex(text, r"\d+\.\d+s")
        self.assertIn("<- current", text)
        self.assertNotIn("Warning", text)

        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(10, current_ip="203.0.113.99")
        self.assertIn(
            "Warning: current IP 203.0.113.99 is not in recorded history.",
            out.getvalue(),
        )

    def test_ip_history_sanitizes_stored_terminal_sequences(self) -> None:
        write_private(
            self.history,
            f"2026-12-23 00:13:56  198.51.100.1 -> 203.0.113.55  "
            f"({BAD_ROUTER_TEXT}, 17s)\n"
            f"malformed {BAD_ROUTER_TEXT}\n",
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(10, current_ip="203.0.113.55")
        rendered = out.getvalue()
        assert_no_terminal_controls(self, rendered)
        self.assertNotIn("owned-title", rendered)
        self.assertNotIn("evil.invalid", rendered)
        self.assertIn("Málaga", rendered)
        self.assertIn("测试", rendered)

    def test_home_header_is_one_line_model_ip_and_time_on_ip(self) -> None:
        now = time.time()
        changed_ts = time.strftime(
            "%Y-%m-%d %H:%M:%S", time.localtime(now - 3600)
        )
        write_private(
            self.history,
            f"{changed_ts}  198.51.100.1 -> 203.0.113.55  (wan, 17.5s)\n",
        )
        header = router.format_home_header("203.0.113.55", now=now)
        self.assertEqual(
            header, "Huawei HG8145V5 · 203.0.113.55 · 1h 0m 0s"
        )
        self.assertNotIn("\n", header)
        self.assertNotIn("Changed", header)
        self.assertNotIn("Uptime", header)
        self.assertNotIn("Boot", header)
        self.assertNotIn("checked", header)

    def test_compact_timestamp_today_vs_older(self) -> None:
        now = time.mktime((2026, 12, 23, 12, 0, 0, 0, 0, -1))
        self.assertEqual(
            router.compact_timestamp("2026-12-23 00:25:50", now), "00:25:50"
        )
        self.assertEqual(
            router.compact_timestamp("2026-12-22 23:59:10", now), "12-22 23:59"
        )
        self.assertEqual(
            router.compact_timestamp("2026-12-23 00:25:50 (wan)", now),
            "00:25:50",
        )
        self.assertEqual(router.compact_timestamp("not recorded", now), "not recorded")

    def test_home_header_prefers_router_wan_uptime_for_time_on_ip(self) -> None:
        now = 1_767_000_000.0
        device = {
            "uptime_s": 7200,
            "ip_uptime_s": 5400,
            "ip_session_for_ip": "203.0.113.55",
            "fetched_at": now,
        }
        with mock.patch.object(router.time, "time", return_value=now):
            header = router.format_home_header("203.0.113.55", device)
        self.assertEqual(
            header, "Huawei HG8145V5 · 203.0.113.55 · 1h 30m 0s"
        )
        self.assertNotIn("Uptime", header)
        self.assertNotIn("Boot", header)

    def test_uptime_start_timestamps_stay_stable_across_redraws(self) -> None:
        fetched_at = 1_767_000_000.0
        device = {
            "uptime_s": 7200,
            "ip_uptime_s": 5400,
            "ip_session_for_ip": "203.0.113.55",
            "fetched_at": fetched_at,
        }
        first_change, first_age = router.ip_session_display(
            "203.0.113.55", device, now=fetched_at
        )
        later_change, later_age = router.ip_session_display(
            "203.0.113.55", device, now=fetched_at + 65
        )
        self.assertEqual(first_change, later_change)
        self.assertEqual(first_age, "1h 30m 0s")
        self.assertEqual(later_age, "1h 31m 5s")
        first_uptime, first_boot = router.format_device_uptime(device, now=fetched_at)
        later_uptime, later_boot = router.format_device_uptime(
            device, now=fetched_at + 65
        )
        self.assertEqual(first_boot, later_boot)
        self.assertEqual(first_uptime, "2h 0m 0s")
        self.assertEqual(later_uptime, "2h 1m 5s")

    def test_ip_session_display_falls_back_when_wan_uptime_is_for_other_ip(self) -> None:
        now = time.time()
        changed_ts = time.strftime(
            "%Y-%m-%d %H:%M:%S", time.localtime(now - 3600)
        )
        write_private(
            self.history,
            f"{changed_ts}  198.51.100.1 -> 203.0.113.55  (wan, 17.5s)\n",
        )
        device = {
            "ip_uptime_s": 7200,
            "ip_session_for_ip": "198.51.100.1",
            "fetched_at": now,
        }
        with mock.patch.object(router.time, "time", return_value=now):
            changed, age = router.ip_session_display("203.0.113.55", device)
        self.assertEqual(changed, f"{changed_ts} (wan)")
        self.assertEqual(age, "1h 0m 0s")
        self.assertEqual(
            router.ip_session_fields("203.0.113.99"), ("not recorded", "unknown")
        )

    def test_history_marks_only_latest_current_ip_session_and_tolerates_bad_lines(self) -> None:
        write_private(
            self.history,
            "2026-12-23 00:00:00  1.1.1.1 -> 2.2.2.2  (wan, 10s)\n"
            "2026-12-23 01:00:00  2.2.2.2 -> 3.3.3.3  (wan, 20s)\n"
            "malformed history line\n"
            "2026-12-23 03:00:00  3.3.3.3 -> 2.2.2.2  (wan, 30s)\n",
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            router.show_ip_history(10, current_ip="2.2.2.2")
        text = out.getvalue()
        self.assertEqual(text.count("<- current"), 1)
        self.assertIn("malformed history line", text)
        self.assertNotIn("Warning", text)


class WlanMacFilterTests(unittest.TestCase):
    ADMIN_MAC = "3c:52:82:5e:77:83"
    CLIENT_MAC = "7c:76:68:8e:8e:bc"

    FILTER_HTML = (
        "\ufeff<html><script>\n"
        "var enableFilter = '1';\r\n"
        "var Mode = '0';\r\n"
        "function stMacFilter(domain, SSIDName, DeviceName, MACAddress) {\n"
        "   this.domain = domain;\n"
        "   this.SSIDName = SSIDName;\n"
        "   this.DeviceName = DeviceName;\n"
        "   this.MACAddress = MACAddress;\n"
        "}\n"
        'var MacFilterSrc = new Array('
        'new stMacFilter("InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",'
        '"SSID-5","HUAWEI_nova_3","7C:76:68:8E:8E:BC"),'
        'new stMacFilter("InternetGatewayDevice.X_HW_Security.WLANMacFilter.2",'
        '"SSID-1","Laptop","24\\x3a95\\x3a2f\\x3ada\\x3adf\\x3a66"),'
        'new stMacFilter("InternetGatewayDevice.X_HW_Security.WLANMacFilter.2",'
        '"SSID-1","Duplicate","11:22:33:44:55:66"),'
        'new stMacFilter("Other.Domain.1","SSID-1","Bad","11:22:33:44:55:66"),'
        "null);\n"
        '<input type="hidden" name="onttoken" id="hwonttoken" value="deadbeef">\n'
        "</script></html>"
    )

    WIFI_HTML = """
    function stWlan(domain,enable,name,ssid,BeaconType,BasicEncrypt,BasicAuth,WPAEncrypt,WPAAuth,IEEE11iEncrypt,IEEE11iAuth,WPAand11iEncrypt,WPAand11iAuth,Channel,LowerLayers,X_HW_Standard,RegulatoryDomain,X_HW_HT20,TransmitPower,X_HW_ServiceEnable,wlHide,wmmEnable,DeviceNum,AutoChannelEnable){}
    new stWlan("InternetGatewayDevice.LANDevice.1.WLANConfiguration.5","1","ath4","Home5","11i","","","TKIPEncryption","PSKAuthentication","AESEncryption","PSKAuthentication","TKIPandAESEncryption","PSKAuthentication","36","x","11ac","EG","3","100","1","1","1","32","1");
    """

    DEVICES_HTML = """
    function USERDev(domain, HostName, IpAddr, MacAddr, PortType, PortID, DevStatus) {
      this.domain = domain; this.HostName = HostName; this.IpAddr = IpAddr;
      this.MacAddr = MacAddr; this.PortType = PortType; this.PortID = PortID;
      this.DevStatus = DevStatus;
    }
    var USERDevInst = new Array(
      new USERDev("1","Desktop","192.168.100.2","3c:52:82:5e:77:83","ETH","LAN1","online"),
      new USERDev("2","Workstation","192.168.100.7","24:95:2f:da:df:66","WIFI","SSID-5","online"),
      new USERDev("3","HUAWEI_nova","0.0.0.0","7c:76:68:8e:8e:bc","WIFI","SSID-5","offline"),
      null);
    """

    def test_normalize_mac_and_ssid(self) -> None:
        self.assertEqual(router.normalize_mac("AA-BB-CC-DD-EE-FF"), "aa:bb:cc:dd:ee:ff")
        self.assertEqual(router.normalize_mac("aabbccddeeff"), "aa:bb:cc:dd:ee:ff")
        self.assertEqual(router.normalize_mac("aabb.ccdd.eeff"), "aa:bb:cc:dd:ee:ff")
        self.assertEqual(router.normalize_mac(" 24:95:2F:DA:DF:66 "), "24:95:2f:da:df:66")
        for bad in (
            "",
            "00:00:00:00:00:00",
            "ff:ff:ff:ff:ff:ff",
            "not-a-mac",
            "1:2:3:4:5:6",
            "aa:bb:cc:dd:ee:ff:00",
        ):
            self.assertIsNone(router.normalize_mac(bad), bad)
        self.assertEqual(router.normalize_wlan_ssid("SSID5"), "SSID-5")
        self.assertEqual(router.normalize_wlan_ssid("ssid-2"), "SSID-2")
        self.assertEqual(router.normalize_wlan_ssid("5"), "SSID-5")
        self.assertEqual(router.normalize_wlan_ssid(" 05 "), "SSID-5")
        for bad in ("", "SSID-0", "SSID-9", "guest", "SSID-"):
            self.assertIsNone(router.normalize_wlan_ssid(bad), bad)

    def test_parse_wlan_mac_filter_state_and_rules(self) -> None:
        parsed = router.parse_wlan_mac_filter(self.FILTER_HTML)
        self.assertTrue(parsed["enabled"])
        self.assertEqual(parsed["policy"], "blacklist")
        self.assertEqual(
            parsed["rules"],
            [
                {
                    "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
                    "ssid": "SSID-5",
                    "device_name": "HUAWEI_nova_3",
                    "mac": "7c:76:68:8e:8e:bc",
                },
                {
                    "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.2",
                    "ssid": "SSID-1",
                    "device_name": "Laptop",
                    "mac": "24:95:2f:da:df:66",
                },
            ],
        )

    def test_parse_wlan_mac_filter_single_quoted_fixture(self) -> None:
        html = (
            "var enableFilter = '1';\n"
            "var Mode = '1';\n"
            "function stMacFilter(domain, SSIDName, DeviceName, MACAddress) {}\n"
            "var MacFilterSrc = new Array(\n"
            "new stMacFilter('InternetGatewayDevice.X_HW_Security.WLANMacFilter.3',"
            "'SSID-5','Tablet\\'s \"Wi-Fi\"','7C:76:68:8E:8E:BC'),\n"
            "new stMacFilter('InternetGatewayDevice.X_HW_Security.WLANMacFilter.4',"
            "'SSID-1','Laptop','24:95:2F:DA:DF:66'),\n"
            "new stMacFilter('Other.Domain.1','SSID-1','Ignored','AA:BB:CC:DD:EE:FF'),"
            "null);\n"
        )
        parsed = router.parse_wlan_mac_filter(html)
        self.assertTrue(parsed["enabled"])
        self.assertEqual(parsed["policy"], "whitelist")
        self.assertEqual(
            parsed["rules"],
            [
                {
                    "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.3",
                    "ssid": "SSID-5",
                    "device_name": "Tablet's \"Wi-Fi\"",
                    "mac": "7c:76:68:8e:8e:bc",
                },
                {
                    "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.4",
                    "ssid": "SSID-1",
                    "device_name": "Laptop",
                    "mac": "24:95:2f:da:df:66",
                },
            ],
        )

    def test_parse_wlan_mac_filter_disabled_whitelist_and_empty(self) -> None:
        html = "var enableFilter = '0';\nvar Mode = '1';\nvar MacFilterSrc = new Array(null);\n"
        parsed = router.parse_wlan_mac_filter(html)
        self.assertFalse(parsed["enabled"])
        self.assertEqual(parsed["policy"], "whitelist")
        self.assertEqual(parsed["rules"], [])
        self.assertEqual(
            router.parse_wlan_mac_filter("")["policy"], "blacklist"
        )

    def test_collect_report_and_wifi_device_filter(self) -> None:
        class FakeSession:
            def fetch_page(self, path: str, referer: str = "/index.asp") -> str:
                if path == router.WLAN_MAC_FILTER_PATH:
                    return self_filter_html
                if path == router.USER_DEVICE_INFO_PATH:
                    return filter_devices_html
                if path == router.WLAN_INFO_PATH:
                    return filter_wifi_html
                raise AssertionError(path)

        self_filter_html = self.FILTER_HTML
        filter_devices_html = self.DEVICES_HTML
        filter_wifi_html = self.WIFI_HTML
        report = router.collect_wlan_mac_filter_report(FakeSession())
        self.assertTrue(report["filter"]["available"])
        self.assertTrue(report["filter"]["enabled"])
        self.assertEqual(len(report["filter"]["rules"]), 2)
        self.assertEqual(len(report["wifi"]), 1)
        self.assertEqual(report["wifi"][0]["band"], "5 GHz")
        self.assertEqual(report["errors"], [])
        wifi_devices = router.management_wifi_devices(report)
        self.assertEqual([d["hostname"] for d in wifi_devices], ["Workstation", "HUAWEI_nova"])

    def test_collect_report_keeps_partial_data_on_errors(self) -> None:
        class PartialSession:
            def fetch_page(self, path: str, referer: str = "/index.asp") -> str:
                if path == router.WLAN_MAC_FILTER_PATH:
                    raise RuntimeError("filter page missing")
                if path == router.WLAN_INFO_PATH:
                    return self_wifi
                return self_devices

        self_devices = self.DEVICES_HTML
        self_wifi = self.WIFI_HTML
        report = router.collect_wlan_mac_filter_report(PartialSession())
        self.assertFalse(report["filter"]["available"])
        self.assertEqual(len(report["devices"]), 3)
        self.assertEqual(len(report["wifi"]), 1)
        self.assertEqual(report["errors"], ["Wi-Fi MAC filter: filter page missing"])
        self.assertEqual(len(router.management_wifi_devices(report)), 2)

    def test_format_report_lists_state_rules_devices_and_warnings(self) -> None:
        report = {
            "filter": {
                "available": True,
                "enabled": True,
                "policy": "blacklist",
                "rules": [
                    {
                        "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
                        "ssid": "SSID-5",
                        "device_name": "HUAWEI_nova_3",
                        "mac": self.CLIENT_MAC,
                    }
                ],
            },
            "wifi": [
                {
                    "domain": "InternetGatewayDevice.LANDevice.1.WLANConfiguration.5",
                    "band": "5 GHz",
                    "enabled": True,
                    "channel": "36",
                    "standard": "11ac",
                    "security": "WPA2-PSK (AES)",
                    "hidden_ssid": False,
                    "wmm": True,
                    "auto_channel": True,
                }
            ],
            "devices": [
                {
                    "hostname": "Workstation",
                    "mac": "24:95:2f:da:df:66",
                    "connection": "WIFI",
                    "interface": "SSID-5",
                    "status": "online",
                },
                {
                    "hostname": "Phone",
                    "mac": self.CLIENT_MAC,
                    "connection": "WIFI",
                    "interface": "SSID-5",
                    "status": "offline",
                },
                {
                    "hostname": "Desktop",
                    "mac": self.ADMIN_MAC,
                    "connection": "ETH",
                    "interface": "LAN1",
                    "status": "online",
                },
            ],
            "errors": ["connected devices timed out"],
        }
        text = router.format_mac_filter_report(report)
        self.assertIn("Wi-Fi Access Control", text)
        self.assertIn("Filter : Enabled", text)
        self.assertIn("Blacklist (listed devices blocked)", text)
        self.assertIn("Rules  : 1 / 32", text)
        self.assertIn("Wi-Fi radios:", text)
        self.assertIn("5 GHz", text)
        self.assertIn("WPA2-PSK (AES)", text)
        self.assertIn("SSID-5", text)
        self.assertIn(self.CLIENT_MAC, text)
        self.assertIn("Workstation", text)
        self.assertIn("[not listed]", text)
        self.assertIn("[listed]", text)
        self.assertNotIn("Desktop", text)
        self.assertIn("Warning: connected devices timed out", text)

        screen = "\n".join(router.format_management_screen(report, "hello"))
        self.assertIn("Add block rule for Wi-Fi device", screen)
        self.assertIn("Remove rule (unblock device)", screen)
        self.assertIn("Switch policy to whitelist", screen)
        self.assertIn("hello", screen)

        whitelist_report = {
            **report,
            "filter": {**report["filter"], "policy": "whitelist"},
        }
        screen = "\n".join(router.format_management_screen(whitelist_report))
        self.assertIn("Add allow rule for Wi-Fi device", screen)
        self.assertIn("Switch policy to blacklist", screen)

        unavailable = {
            "filter": {"available": False, "enabled": False, "policy": "blacklist", "rules": []},
            "devices": [],
            "errors": [],
        }
        text = router.format_mac_filter_report(unavailable)
        self.assertIn("state unavailable", text)
        self.assertNotIn("MAC filter rules:", text)
        self.assertIn("Wi-Fi devices: none", text)

    def test_whitelist_guard_requires_rules_and_admin_mac(self) -> None:
        protected = {self.ADMIN_MAC}
        empty = {"enabled": False, "policy": "whitelist", "rules": []}
        self.assertIn("no allow rules", router.mac_filter_whitelist_problem(empty, protected))
        no_admin = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.CLIENT_MAC, "ssid": "SSID-5"}],
        }
        self.assertIn(
            "without an allow rule for this computer's MAC",
            router.mac_filter_whitelist_problem(no_admin, protected),
        )
        safe = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [
                {"mac": self.CLIENT_MAC, "ssid": "SSID-5"},
                {"mac": self.ADMIN_MAC, "ssid": "SSID-1"},
            ],
        }
        self.assertIsNone(router.mac_filter_whitelist_problem(safe, protected))
        self.assertIn(
            "Cannot determine this computer's MAC",
            router.mac_filter_whitelist_problem(safe, set()),
        )

    def test_add_and_remove_guards_protect_admin_mac(self) -> None:
        protected = {self.ADMIN_MAC}
        blacklist = {"enabled": True, "policy": "blacklist", "rules": []}
        self.assertIn(
            "Refusing to block this computer's MAC",
            router.mac_filter_add_problem(blacklist, self.ADMIN_MAC, protected),
        )
        self.assertIsNone(
            router.mac_filter_add_problem(blacklist, self.CLIENT_MAC, protected)
        )
        self.assertIn(
            "Invalid MAC address",
            router.mac_filter_add_problem(blacklist, "nope", protected),
        )
        whitelist = {"enabled": True, "policy": "whitelist", "rules": []}
        self.assertIsNone(
            router.mac_filter_add_problem(whitelist, self.ADMIN_MAC, protected)
        )
        admin_rule = {
            "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
            "mac": self.ADMIN_MAC,
            "ssid": "SSID-1",
        }
        self.assertIn(
            "Refusing to remove the whitelist rule for this computer's MAC",
            router.mac_filter_remove_problem(
                {"enabled": True, "policy": "whitelist", "rules": [admin_rule]},
                admin_rule,
                protected,
            ),
        )
        client_rule = {**admin_rule, "mac": self.CLIENT_MAC}
        self.assertIn(
            "Refusing to remove the last whitelist rule",
            router.mac_filter_remove_problem(
                {"enabled": True, "policy": "whitelist", "rules": [client_rule]},
                client_rule,
                protected,
            ),
        )
        self.assertIsNone(
            router.mac_filter_remove_problem(
                {"enabled": True, "policy": "blacklist", "rules": [admin_rule]},
                admin_rule,
                protected,
            )
        )

    def test_structured_whitelist_guard_requires_active_interface_ssid_rule(self) -> None:
        records = [
            {
                "interface": "wlan0",
                "mac": self.ADMIN_MAC,
                "ssid": "SSID-5",
                "wireless": True,
                "active": True,
            }
        ]
        mismatched_ssid = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.ADMIN_MAC, "ssid": "SSID-1"}],
        }
        problem = router.mac_filter_whitelist_problem(mismatched_ssid, records)
        self.assertIn("Wi-Fi interface/SSID", problem)
        self.assertIn("SSID-5", problem)

        other_mac = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.CLIENT_MAC, "ssid": "SSID-5"}],
        }
        problem = router.mac_filter_whitelist_problem(other_mac, records)
        self.assertIn("Wi-Fi interface/SSID", problem)

        matching = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.ADMIN_MAC.upper(), "ssid": "5"}],
        }
        self.assertIsNone(router.mac_filter_whitelist_problem(matching, records))

    def test_structured_whitelist_guard_requires_every_active_interface_and_ssid(self) -> None:
        records = [
            {
                "interface": "wlan0",
                "mac": self.ADMIN_MAC,
                "ssid": "SSID-5",
                "wireless": True,
                "active": True,
            },
            {
                "interface": "wlan1",
                "mac": self.CLIENT_MAC,
                "ssid": "SSID-2",
                "wireless": True,
                "active": True,
            },
        ]
        partial = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.ADMIN_MAC, "ssid": "SSID-5"}],
        }
        problem = router.mac_filter_whitelist_problem(partial, records)
        self.assertIsNotNone(problem)
        self.assertIn(self.CLIENT_MAC, problem)
        self.assertIn("SSID-2", problem)

        complete = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [
                {"mac": self.ADMIN_MAC, "ssid": "SSID-5"},
                {"mac": self.CLIENT_MAC, "ssid": "SSID-2"},
            ],
        }
        self.assertIsNone(router.mac_filter_whitelist_problem(complete, records))

        tuple_records = [("wlan0", self.ADMIN_MAC, "SSID-5")]
        self.assertIsNone(
            router.mac_filter_whitelist_problem(
                {
                    "enabled": False,
                    "policy": "whitelist",
                    "rules": [{"mac": self.ADMIN_MAC, "ssid": "SSID-5"}],
                },
                tuple_records,
            )
        )
        self.assertIsNotNone(
            router.mac_filter_whitelist_problem(
                {
                    "enabled": False,
                    "policy": "whitelist",
                    "rules": [{"mac": self.ADMIN_MAC, "ssid": "SSID-1"}],
                },
                tuple_records,
            )
        )

    def test_structured_whitelist_guard_fails_closed_when_active_ssid_unknown(self) -> None:
        records = [
            {
                "interface": "wlan0",
                "mac": self.ADMIN_MAC,
                "ssid": None,
                "wireless": True,
                "active": True,
            }
        ]
        state = {
            "enabled": False,
            "policy": "whitelist",
            "rules": [{"mac": self.ADMIN_MAC, "ssid": "SSID-5"}],
        }
        problem = router.mac_filter_whitelist_problem(state, records)
        self.assertIsNotNone(problem)
        self.assertIn("Cannot determine", problem)
        self.assertIn("Wi-Fi interface/SSID", problem)

        wired_only = [
            {
                "interface": "eno1",
                "mac": self.ADMIN_MAC,
                "ssid": None,
                "wireless": False,
                "active": True,
            }
        ]
        problem = router.mac_filter_whitelist_problem(state, wired_only)
        self.assertIsNotNone(problem)
        self.assertIn("Cannot determine", problem)

    def test_structured_whitelist_remove_guard_matches_interface_and_ssid(self) -> None:
        records = [
            {
                "interface": "wlan0",
                "mac": self.ADMIN_MAC,
                "ssid": "SSID-5",
                "wireless": True,
                "active": True,
            }
        ]
        admin_rule = {"mac": self.ADMIN_MAC, "ssid": "SSID-5"}
        same_mac_other_ssid = {"mac": self.ADMIN_MAC, "ssid": "SSID-1"}
        other_rule = {"mac": self.CLIENT_MAC, "ssid": "SSID-5"}
        whitelist = {
            "enabled": True,
            "policy": "whitelist",
            "rules": [admin_rule, same_mac_other_ssid, other_rule],
        }
        protected_problem = router.mac_filter_remove_problem(
            whitelist, admin_rule, records
        )
        self.assertIn("whitelist rule for this computer", protected_problem)
        self.assertIn("SSID-5", protected_problem)
        self.assertIsNone(
            router.mac_filter_remove_problem(whitelist, same_mac_other_ssid, records)
        )
        self.assertIsNone(
            router.mac_filter_remove_problem(whitelist, other_rule, records)
        )

        unknown_ssid_records = [
            {
                "interface": "wlan0",
                "mac": self.ADMIN_MAC,
                "ssid": None,
                "wireless": True,
                "active": True,
            }
        ]
        unknown_problem = router.mac_filter_remove_problem(
            whitelist, admin_rule, unknown_ssid_records
        )
        self.assertIsNotNone(unknown_problem)
        self.assertIn("Cannot determine", unknown_problem)

    def test_local_host_interfaces_maps_report_ssid_and_wireless_state(self) -> None:
        with tempfile.TemporaryDirectory(prefix="router-sysfs-") as tmp:
            sysfs = pathlib.Path(tmp) / "net"
            wlan = sysfs / "wlan0"
            wired = sysfs / "eno1"
            wlan.mkdir(parents=True)
            wired.mkdir(parents=True)
            (wlan / "wireless").mkdir()
            (wlan / "address").write_text(f"{self.ADMIN_MAC}\n", encoding="ascii")
            (wlan / "operstate").write_text("up\n", encoding="ascii")
            (wired / "address").write_text(f"{self.CLIENT_MAC}\n", encoding="ascii")
            (wired / "operstate").write_text("up\n", encoding="ascii")
            report = {
                "devices": [
                    {
                        "mac": self.ADMIN_MAC,
                        "connection": "WIFI",
                        "interface": "SSID-5",
                        "status": "online",
                    }
                ]
            }
            with mock.patch.object(router, "SYSFS_NET_PATH", sysfs):
                records = router.local_host_interfaces(report)
                self.assertEqual(router.local_host_macs(), {self.ADMIN_MAC, self.CLIENT_MAC})
        by_interface = {record["interface"]: record for record in records}
        self.assertEqual(by_interface["wlan0"]["mac"], self.ADMIN_MAC)
        self.assertEqual(by_interface["wlan0"]["ssid"], "SSID-5")
        self.assertTrue(by_interface["wlan0"]["wireless"])
        self.assertTrue(by_interface["wlan0"]["active"])
        self.assertIsNone(by_interface["eno1"]["ssid"])
        self.assertFalse(by_interface["eno1"]["wireless"])

    def test_add_rule_keeps_write_rule_name_separate_from_sanitized_display(self) -> None:
        raw_name = "  \x1b[31mMy\nPhone\x1b[0m  "
        self.assertEqual(
            router.sanitize_rule_name(raw_name, "fallback"),
            "[31mMy Phone[0m",
        )
        opener = RecordingOpener([FakeResponse(body="<html>ok</html>")])
        with mock.patch.object(router, "fetch_csrf_token", return_value="tok123"), \
                self.assertLogs(router.logger, level="INFO") as logs:
            router.add_wlan_mac_rule(
                opener,
                "https://192.168.100.1",
                self.CLIENT_MAC,
                "5",
                raw_name,
            )
        posted = urllib.parse.parse_qs(opener.requests[0].data.decode())
        self.assertEqual(posted["x.DeviceName"], ["[31mMy Phone[0m"])
        rendered_logs = "\n".join(logs.output)
        assert_no_terminal_controls(self, rendered_logs)
        self.assertIn("My Phone", rendered_logs)
        self.assertNotIn("[31m", rendered_logs)
        self.assertNotIn("[0m", rendered_logs)

    def test_add_rule_posts_expected_form(self) -> None:
        opener = RecordingOpener([FakeResponse(body="<html>ok</html>")])
        with mock.patch.object(router, "fetch_csrf_token", return_value="tok123") as token_mock:
            router.add_wlan_mac_rule(
                opener, "https://192.168.100.1", "AA-BB-CC-DD-EE-FF", "5", " My Phone\n"
            )
        token_mock.assert_called_once_with(
            opener, "https://192.168.100.1", router.WLAN_MAC_FILTER_PATH
        )
        req = opener.requests[0]
        self.assertEqual(
            req.full_url,
            "https://192.168.100.1/html/bbsp/wlanmacfilter/add.cgi"
            "?x=InternetGatewayDevice.X_HW_Security.WLANMacFilter"
            "&RequestFile=html/bbsp/wlanmacfilter/wlanmacfilter.asp",
        )
        self.assertEqual(req.get_method(), "POST")
        self.assertEqual(
            urllib.parse.parse_qs(req.data.decode()),
            {
                "x.SourceMACAddress": ["aa:bb:cc:dd:ee:ff"],
                "x.SSIDName": ["SSID-5"],
                "x.DeviceName": ["My Phone"],
                "x.Enable": ["1"],
                "x.X_HW_Token": ["tok123"],
            },
        )

    def test_add_rule_rejects_bad_input_without_network(self) -> None:
        opener = RecordingOpener([])
        with mock.patch.object(router, "fetch_csrf_token") as token_mock:
            with self.assertRaises(ValueError):
                router.add_wlan_mac_rule(opener, "https://192.168.100.1", "bad", "5")
            with self.assertRaises(ValueError):
                router.add_wlan_mac_rule(
                    opener, "https://192.168.100.1", "aa:bb:cc:dd:ee:ff", "SSID-99"
                )
        token_mock.assert_not_called()

    def test_delete_rule_posts_domain_and_token(self) -> None:
        opener = RecordingOpener([FakeResponse(body="<html>ok</html>")])
        domain = "InternetGatewayDevice.X_HW_Security.WLANMacFilter.2"
        with mock.patch.object(router, "fetch_csrf_token", return_value="tok456"):
            router.delete_wlan_mac_rule(opener, "https://192.168.100.1", domain)
        req = opener.requests[0]
        self.assertIn("/del.cgi?x=InternetGatewayDevice.X_HW_Security.WLANMacFilter", req.full_url)
        self.assertEqual(
            urllib.parse.parse_qs(req.data.decode(), keep_blank_values=True),
            {domain: [""], "x.X_HW_Token": ["tok456"]},
        )
        with self.assertRaises(ValueError):
            router.delete_wlan_mac_rule(opener, "https://192.168.100.1", "Other.Domain.1")

    def test_set_filter_state_posts_right_and_policy(self) -> None:
        opener = RecordingOpener(
            [FakeResponse(body="ok"), FakeResponse(body="ok")]
        )
        with mock.patch.object(router, "fetch_csrf_token", return_value="tok789"):
            router.set_wlan_mac_filter_state(
                opener, "https://192.168.100.1", enabled=True, policy="whitelist"
            )
            router.set_wlan_mac_filter_state(
                opener, "https://192.168.100.1", enabled=False, policy="blacklist"
            )
        first = urllib.parse.parse_qs(opener.requests[0].data.decode())
        self.assertEqual(
            first,
            {
                "x.WlanMacFilterRight": ["1"],
                "x.WlanMacFilterPolicy": ["1"],
                "x.X_HW_Token": ["tok789"],
            },
        )
        self.assertIn("/set.cgi?x=InternetGatewayDevice.X_HW_Security", opener.requests[0].full_url)
        second = urllib.parse.parse_qs(opener.requests[1].data.decode())
        self.assertEqual(
            second,
            {
                "x.WlanMacFilterRight": ["0"],
                "x.WlanMacFilterPolicy": ["0"],
                "x.X_HW_Token": ["tok789"],
            },
        )
        with self.assertRaises(ValueError):
            router.set_wlan_mac_filter_state(
                opener, "https://192.168.100.1", enabled=True, policy="other"
            )

    def test_write_rejects_login_page_and_http_errors(self) -> None:
        with mock.patch.object(router, "fetch_csrf_token", return_value="tok"):
            opener = RecordingOpener(
                [
                    FakeResponse(
                        body='<form action="login.cgi"><input name="username"></form>'
                    ),
                    FakeResponse(body="server error", status=500),
                ]
            )
            with self.assertRaisesRegex(RuntimeError, "returned the login page"):
                router.set_wlan_mac_filter_state(
                    opener, "https://192.168.100.1", enabled=False, policy="blacklist"
                )
            with self.assertRaisesRegex(RuntimeError, "HTTP 500"):
                router.set_wlan_mac_filter_state(
                    opener, "https://192.168.100.1", enabled=False, policy="blacklist"
                )

    def test_apply_router_change_verifies_model_and_logs_out(self) -> None:
        opener = mock.MagicMock()
        events: list[str] = []

        def fake_verify(*args: object) -> None:
            events.append("verify")

        def fake_callback(passed_opener: object) -> None:
            events.append("callback")
            self.assertIs(passed_opener, opener)

        def fake_logout(*args: object) -> None:
            events.append("logout")

        with mock.patch.object(router, "build_opener", return_value=(opener, "cj")), \
                mock.patch.object(router, "login", side_effect=lambda *a: events.append("login")), \
                mock.patch.object(router, "verify_router_model", side_effect=fake_verify), \
                mock.patch.object(router, "logout", side_effect=fake_logout), \
                mock.patch.object(router, "close_router_connections") as close_mock:
            router.apply_router_change(
                "https://192.168.100.1", "admin", "pw", "test", fake_callback
            )
        self.assertEqual(events, ["login", "verify", "callback", "logout"])
        close_mock.assert_called_once_with(opener)

        events.clear()
        with mock.patch.object(router, "build_opener", return_value=(opener, "cj")), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "verify_router_model"), \
                mock.patch.object(router, "logout", side_effect=fake_logout), \
                mock.patch.object(router, "close_router_connections") as close_mock:
            with self.assertRaisesRegex(RuntimeError, "boom"):
                router.apply_router_change(
                    "https://192.168.100.1",
                    "admin",
                    "pw",
                    "test",
                    mock.Mock(side_effect=RuntimeError("boom")),
                )
        self.assertEqual(events, ["logout"])
        close_mock.assert_called_once_with(opener)

    def test_show_mac_filter_status_wrapper_is_readonly(self) -> None:
        report = {
            "filter": {"available": True, "enabled": False, "policy": "blacklist", "rules": []},
            "devices": [],
            "errors": [],
        }
        opener = mock.MagicMock()
        session = mock.MagicMock()
        session.fetch_page.return_value = self.DEVICES_HTML
        with mock.patch.object(router, "build_opener", return_value=(opener, "cj")), \
                mock.patch.object(router, "login"), \
                mock.patch.object(router, "logout") as logout_mock, \
                mock.patch.object(router, "close_router_connections") as close_mock, \
                mock.patch.object(router, "RouterReadSession", return_value=session), \
                mock.patch.object(router, "verify_session_model"), \
                mock.patch.object(router, "collect_wlan_mac_filter_report", return_value=report), \
                contextlib.redirect_stdout(io.StringIO()) as out:
            result = router.show_mac_filter_status(
                "https://192.168.100.1", "admin", "pw"
            )
        self.assertIs(result, report)
        self.assertIn("Wi-Fi Access Control", out.getvalue())
        logout_mock.assert_called_once_with(opener, "https://192.168.100.1")
        close_mock.assert_called_once_with(opener)


class ManagementMenuTests(StateDirTestCase):
    ADMIN_MAC = "3c:52:82:5e:77:83"
    CLIENT_MAC = "7c:76:68:8e:8e:bc"

    def _rule(self, mac: str = CLIENT_MAC, ssid: str = "SSID-5", name: str = "Phone") -> dict[str, str]:
        return {
            "domain": "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
            "ssid": ssid,
            "device_name": name,
            "mac": mac,
        }

    def _report(
        self,
        *,
        enabled: bool = False,
        policy: str = "blacklist",
        rules: list[dict[str, str]] | None = None,
    ) -> dict[str, object]:
        devices = [
            {
                "hostname": "Phone",
                "ip": "192.168.100.7",
                "mac": self.CLIENT_MAC,
                "connection": "WIFI",
                "interface": "SSID-5",
                "status": "online",
            },
            {
                "hostname": "Desktop",
                "ip": "192.168.100.2",
                "mac": self.ADMIN_MAC,
                "connection": "ETH",
                "interface": "LAN1",
                "status": "online",
            },
        ]
        return {
            "filter": {
                "available": True,
                "enabled": enabled,
                "policy": policy,
                "rules": rules or [],
            },
            "devices": devices,
            "errors": [],
        }

    def _run(self, report_fetcher, keys: list[str], lines: list[str] | None = None):
        out = io.StringIO()
        opener = mock.sentinel.opener

        def fake_apply(base, username, password, label, callback):
            callback(opener)

        with mock.patch.object(router, "read_key", side_effect=keys), \
                mock.patch.object(router, "read_line", side_effect=lines or []), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(router, "apply_router_change", side_effect=fake_apply), \
                contextlib.redirect_stdout(out):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=report_fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        return out.getvalue(), opener

    def test_refresh_and_back(self) -> None:
        reports = [self._report(), self._report(enabled=True, policy="whitelist")]
        output, _ = self._run(
            mock.Mock(side_effect=reports), ["1", "0"]
        )
        self.assertIn("Filter : Disabled", output)
        self.assertIn("Filter : Enabled", output)
        self.assertIn("Whitelist (only listed devices allowed)", output)

    def test_add_device_rule_confirms_and_verifies(self) -> None:
        initial = self._report()
        updated = self._report(rules=[self._rule()])
        fetcher = mock.Mock(side_effect=[initial, updated])
        opener = mock.sentinel.opener
        with mock.patch.object(router, "read_key", side_effect=["2", "y", "0"]), \
                mock.patch.object(router, "read_line", return_value="1"), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "add_wlan_mac_rule") as add_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        add_mock.assert_called_once_with(
            opener, "https://192.168.100.1", self.CLIENT_MAC, "SSID-5", "Phone"
        )
        self.assertEqual(fetcher.call_count, 2)
        self.assertIn("Added block rule", out.getvalue())

    def test_add_device_rule_refuses_admin_mac(self) -> None:
        report = self._report()
        report["devices"] = [
            {
                "hostname": "Desktop",
                "mac": self.ADMIN_MAC,
                "connection": "WIFI",
                "interface": "SSID-5",
                "status": "online",
            }
        ]
        fetcher = mock.Mock(return_value=report)
        output, _ = self._run(
            fetcher, ["2", "0"], lines=["1"]
        )
        self.assertIn("Refusing to block this computer's MAC", output)

    def test_remove_rule_confirms_and_verifies(self) -> None:
        initial = self._report(rules=[self._rule()])
        updated = self._report(rules=[])
        fetcher = mock.Mock(side_effect=[initial, updated])
        opener = mock.sentinel.opener
        with mock.patch.object(router, "read_key", side_effect=["3", "y", "0"]), \
                mock.patch.object(router, "read_line", return_value="1"), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "delete_wlan_mac_rule") as delete_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        delete_mock.assert_called_once_with(
            opener,
            "https://192.168.100.1",
            "InternetGatewayDevice.X_HW_Security.WLANMacFilter.1",
        )
        self.assertIn("Removed rule", out.getvalue())

    def test_remove_whitelist_admin_rule_is_refused(self) -> None:
        initial = self._report(
            enabled=True,
            policy="whitelist",
            rules=[self._rule(mac=self.ADMIN_MAC, ssid="SSID-1", name="Desktop")],
        )
        fetcher = mock.Mock(return_value=initial)
        with mock.patch.object(router, "read_key", side_effect=["3", "0"]), \
                mock.patch.object(router, "read_line", return_value="1"), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(router, "apply_router_change") as apply_mock, \
                mock.patch.object(router, "delete_wlan_mac_rule") as delete_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        apply_mock.assert_not_called()
        delete_mock.assert_not_called()
        self.assertIn("Refusing to remove the whitelist rule", out.getvalue())

    def test_enable_blacklist_filter_and_disable(self) -> None:
        initial = self._report(enabled=False)
        enabled = self._report(enabled=True)
        fetcher = mock.Mock(side_effect=[initial, enabled])
        opener = mock.sentinel.opener
        with mock.patch.object(router, "read_key", side_effect=["4", "y", "0"]), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "set_wlan_mac_filter_state") as set_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        set_mock.assert_called_once_with(
            opener, "https://192.168.100.1", enabled=True, policy="blacklist"
        )
        self.assertIn("Wi-Fi MAC filter enabled", out.getvalue())

        initial = self._report(enabled=True)
        disabled = self._report(enabled=False)
        fetcher = mock.Mock(side_effect=[initial, disabled])
        with mock.patch.object(router, "read_key", side_effect=["4", "y", "0"]), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "set_wlan_mac_filter_state") as set_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        set_mock.assert_called_once_with(
            opener, "https://192.168.100.1", enabled=False, policy="blacklist"
        )
        self.assertIn("Wi-Fi MAC filter disabled", out.getvalue())

    def test_enable_whitelist_refused_without_rules_or_admin_rule(self) -> None:
        report = self._report(enabled=False, policy="whitelist", rules=[])
        output, _ = self._run(mock.Mock(return_value=report), ["4", "0"])
        self.assertIn("Refusing whitelist mode with no allow rules", output)

        report = self._report(
            enabled=False,
            policy="whitelist",
            rules=[self._rule(mac=self.CLIENT_MAC)],
        )
        output, _ = self._run(mock.Mock(return_value=report), ["4", "0"])
        self.assertIn("without an allow rule for this computer's MAC", output)

    def test_switch_to_whitelist_requires_safety_rule_and_confirms(self) -> None:
        blocked = self._report(
            enabled=True, policy="blacklist", rules=[self._rule(mac=self.CLIENT_MAC)]
        )
        output, _ = self._run(mock.Mock(return_value=blocked), ["5", "0"])
        self.assertIn("without an allow rule for this computer's MAC", output)

        initial = self._report(
            enabled=True,
            policy="blacklist",
            rules=[
                self._rule(mac=self.CLIENT_MAC),
                self._rule(mac=self.ADMIN_MAC, ssid="SSID-1", name="Desktop"),
            ],
        )
        updated = self._report(
            enabled=True,
            policy="whitelist",
            rules=initial["filter"]["rules"],
        )
        fetcher = mock.Mock(side_effect=[initial, updated])
        opener = mock.sentinel.opener
        with mock.patch.object(router, "read_key", side_effect=["5", "y", "0"]), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "set_wlan_mac_filter_state") as set_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        set_mock.assert_called_once_with(
            opener, "https://192.168.100.1", enabled=True, policy="whitelist"
        )
        self.assertIn("policy set to whitelist", out.getvalue())

    def test_management_screen_prompts_and_logs_sanitize_router_text(self) -> None:
        report = self._report(
            rules=[
                self._rule(
                    mac="aa:bb:cc:dd:ee:ff",
                    ssid="SSID-5",
                    name=BAD_ROUTER_TEXT,
                )
            ]
        )
        report["devices"] = [
            {
                "hostname": BAD_ROUTER_TEXT,
                "ip": "192.168.100.7",
                "mac": self.CLIENT_MAC,
                "connection": "WIFI",
                "interface": "SSID-5",
                "status": "online",
            }
        ]
        report["errors"] = [f"fetch warning: {BAD_ROUTER_TEXT}"]
        for keys, expected_prompt in ((["2", "n", "0"], "Add block rule"), (["3", "n", "0"], "Remove rule")):
            prompts: list[str] = []
            answers = iter(keys)
            out = io.StringIO()

            def fake_read_key(prompt: str, *args: object, **kwargs: object) -> str:
                prompts.append(prompt)
                return next(answers)

            with mock.patch.object(router, "read_key", side_effect=fake_read_key), \
                    mock.patch.object(router, "read_line", return_value="1"), \
                    mock.patch.object(router, "clear_screen"), \
                    contextlib.redirect_stdout(out):
                router.run_management_menu(
                    "https://192.168.100.1",
                    "admin",
                    "pw",
                    report_fetcher=mock.Mock(return_value=report),
                    protected_macs={self.ADMIN_MAC},
                )
            rendered = out.getvalue()
            rendered_prompts = "\n".join(prompts)
            assert_no_terminal_controls(self, rendered)
            assert_no_terminal_controls(self, rendered_prompts)
            for text in (rendered, rendered_prompts):
                self.assertNotIn("owned-title", text)
                self.assertNotIn("evil.invalid", text)
                self.assertIn("Málaga", text)
                self.assertIn("测试", text)
            self.assertTrue(any(expected_prompt in prompt for prompt in prompts))

        bad = BAD_ROUTER_TEXT
        out = io.StringIO()
        with mock.patch.object(router, "clear_screen"), \
                self.assertLogs(router.logger, level="ERROR") as logs, \
                contextlib.redirect_stdout(out):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=mock.Mock(side_effect=RuntimeError(bad)),
                protected_macs={self.ADMIN_MAC},
            )
        rendered_logs = "\n".join(logs.output)
        assert_no_terminal_controls(self, out.getvalue())
        assert_no_terminal_controls(self, rendered_logs)
        self.assertIn("Málaga", out.getvalue())
        self.assertIn("Málaga", rendered_logs)
        self.assertNotIn("owned-title", rendered_logs)
        self.assertNotIn("evil.invalid", rendered_logs)

        report = self._report()
        out = io.StringIO()
        with mock.patch.object(router, "read_key", side_effect=["2", "y", "0"]), \
                mock.patch.object(router, "read_line", return_value="1"), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(router, "apply_router_change", side_effect=RuntimeError(bad)), \
                self.assertLogs(router.logger, level="ERROR") as logs, \
                contextlib.redirect_stdout(out):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=mock.Mock(return_value=report),
                protected_macs={self.ADMIN_MAC},
            )
        rendered_logs = "\n".join(logs.output)
        assert_no_terminal_controls(self, out.getvalue())
        assert_no_terminal_controls(self, rendered_logs)
        self.assertIn("Málaga", out.getvalue())
        self.assertIn("Málaga", rendered_logs)
        self.assertNotIn("owned-title", rendered_logs)
        self.assertNotIn("evil.invalid", rendered_logs)

    def test_management_default_uses_report_ssid_association(self) -> None:
        with tempfile.TemporaryDirectory(prefix="router-sysfs-") as tmp:
            sysfs = pathlib.Path(tmp) / "net"
            wlan = sysfs / "wlan0"
            wlan.mkdir(parents=True)
            (wlan / "wireless").mkdir()
            (wlan / "address").write_text(f"{self.ADMIN_MAC}\n", encoding="ascii")
            (wlan / "operstate").write_text("up\n", encoding="ascii")
            report = self._report(
                enabled=False,
                policy="whitelist",
                rules=[self._rule(mac=self.ADMIN_MAC, ssid="SSID-1", name="Desktop")],
            )
            report["devices"] = [
                {
                    "hostname": "Desktop",
                    "mac": self.ADMIN_MAC,
                    "connection": "WIFI",
                    "interface": "SSID-5",
                    "status": "online",
                }
            ]
            out = io.StringIO()
            with mock.patch.object(router, "SYSFS_NET_PATH", sysfs), \
                    mock.patch.object(router, "read_key", side_effect=["4", "0"]), \
                    mock.patch.object(router, "clear_screen"), \
                    mock.patch.object(router, "set_wlan_mac_filter_state") as set_mock, \
                    contextlib.redirect_stdout(out):
                router.run_management_menu(
                    "https://192.168.100.1",
                    "admin",
                    "pw",
                    report_fetcher=mock.Mock(return_value=report),
                )
        set_mock.assert_not_called()
        self.assertIn("Wi-Fi interface/SSID", out.getvalue())
        self.assertIn("SSID-5", out.getvalue())

    def test_add_rule_by_mac_validates_and_confirms(self) -> None:
        initial = self._report()
        updated = self._report(
            rules=[self._rule(mac="aa:bb:cc:dd:ee:ff", ssid="SSID-2", name="Tablet")]
        )
        fetcher = mock.Mock(side_effect=[initial, updated])
        opener = mock.sentinel.opener
        with mock.patch.object(router, "read_key", side_effect=["6", "y", "0"]), \
                mock.patch.object(
                    router, "read_line", side_effect=["AA-BB-CC-DD-EE-FF", "2", "Tablet"]
                ), \
                mock.patch.object(router, "clear_screen"), \
                mock.patch.object(
                    router,
                    "apply_router_change",
                    side_effect=lambda base, user, pw, label, callback: callback(opener),
                ), \
                mock.patch.object(router, "add_wlan_mac_rule") as add_mock, \
                contextlib.redirect_stdout(out := io.StringIO()):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=fetcher,
                protected_macs={self.ADMIN_MAC},
            )
        add_mock.assert_called_once_with(
            opener, "https://192.168.100.1", "aa:bb:cc:dd:ee:ff", "SSID-2", "Tablet"
        )
        self.assertIn("Added block rule", out.getvalue())

    def test_add_rule_by_mac_rejects_invalid_duplicate_and_admin(self) -> None:
        report = self._report(rules=[self._rule()])
        output, _ = self._run(
            mock.Mock(return_value=report),
            ["6", "6", "6", "0"],
            lines=[
                "not-a-mac",
                self.CLIENT_MAC,
                "5",
                self.ADMIN_MAC,
                "1",
            ],
        )
        self.assertIn("Invalid MAC address", output)
        self.assertIn("Rule already exists", output)
        self.assertIn("Refusing to block this computer's MAC", output)

    def test_fetch_failure_returns_cleanly(self) -> None:
        out = io.StringIO()
        with mock.patch.object(router, "clear_screen"), \
                self.assertLogs(router.logger, level="ERROR"), \
                contextlib.redirect_stdout(out):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=mock.Mock(side_effect=RuntimeError("router offline")),
                protected_macs={self.ADMIN_MAC},
            )
        self.assertIn("FAILED: router offline", out.getvalue())

    def test_eof_and_keyboard_interrupt_return_cleanly(self) -> None:
        report = self._report()
        out = io.StringIO()
        with mock.patch.object(router, "read_key", side_effect=EOFError), \
                mock.patch.object(router, "clear_screen"), \
                contextlib.redirect_stdout(out):
            router.run_management_menu(
                "https://192.168.100.1",
                "admin",
                "pw",
                report_fetcher=mock.Mock(return_value=report),
                protected_macs={self.ADMIN_MAC},
            )

    def test_main_mac_filter_readonly_and_json_validation(self) -> None:
        def fake_setting(values: dict[str, str], key: str, default: str | None = None):
            return {"ROUTER_USER": "admin", "ROUTER_PASS": "pw"}.get(key, default)

        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging"), \
                mock.patch.object(router, "show_mac_filter_status", return_value={"errors": []}) as show_mock, \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py", "--mac-filter", "--json"]):
            rc = router.main()
        self.assertEqual(rc, 0)
        show_mock.assert_called_once_with(
            "https://192.168.100.1", "admin", "pw", as_json=True
        )

        err = io.StringIO()
        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py", "--json"]), \
                mock.patch.object(sys, "stderr", err), \
                contextlib.redirect_stderr(err):
            with self.assertRaises(SystemExit) as raised:
                router.main()
        self.assertEqual(raised.exception.code, 2)
        self.assertIn("--mac-filter", err.getvalue())

        with mock.patch.object(router, "load_env_file", return_value={}), \
                mock.patch.object(router, "resolve_setting", side_effect=fake_setting), \
                mock.patch.object(router, "setup_logging"), \
                mock.patch.object(router, "show_mac_filter_status", return_value={"errors": ["boom"]}), \
                mock.patch.object(sys, "argv", ["WE_HG8145V5.py", "--mac-filter"]):
            self.assertEqual(router.main(), 1)


if __name__ == "__main__":
    unittest.main()
