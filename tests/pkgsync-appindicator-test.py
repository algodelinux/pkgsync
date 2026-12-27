#!/usr/bin/env python3
import importlib.machinery
import importlib.util
import sys
import types
import unittest
from datetime import datetime
from pathlib import Path

IDLE_CALLS = []
TIMEOUT_CALLS = []
NOTIFICATIONS = []


def idle_add(callback, *args):
    IDLE_CALLS.append((callback, args))
    return len(IDLE_CALLS)


def timeout_add_seconds(seconds, callback, *args):
    TIMEOUT_CALLS.append((seconds, callback, args))
    return len(TIMEOUT_CALLS)


class FakeNotification:
    def __init__(self, title, message, icon):
        self.title = title
        self.message = message
        self.icon = icon
        self.urgency = None
        self.shown = False
        self.closed = False
        NOTIFICATIONS.append(self)

    def set_urgency(self, urgency):
        self.urgency = urgency

    def show(self):
        self.shown = True

    def close(self):
        self.closed = True


def notification_new(title, message, icon):
    return FakeNotification(title, message, icon)


gi = types.ModuleType("gi")
gi.require_version = lambda *_: None
repository = types.ModuleType("gi.repository")
repository.Gtk = types.SimpleNamespace()
repository.AppIndicator3 = types.SimpleNamespace()
repository.GLib = types.SimpleNamespace(
    idle_add=idle_add,
    timeout_add_seconds=timeout_add_seconds,
    usleep=lambda _: None,
    PRIORITY_DEFAULT=0,
    unix_signal_add=lambda *_: 1,
)
repository.Notify = types.SimpleNamespace(
    Notification=types.SimpleNamespace(new=notification_new),
    Urgency=types.SimpleNamespace(CRITICAL="critical"),
)
gi.repository = repository
sys.modules["gi"] = gi
sys.modules["gi.repository"] = repository

psutil = types.ModuleType("psutil")
psutil.NoSuchProcess = type("NoSuchProcess", (Exception,), {})
psutil.AccessDenied = type("AccessDenied", (Exception,), {})
psutil.STATUS_ZOMBIE = "zombie"
psutil.process_iter = lambda attrs: iter(())
sys.modules["psutil"] = psutil

sys.dont_write_bytecode = True

MODULE_PATH = Path(__file__).resolve().parents[1] / "usr/bin/pkgsync-appindicator"
LOADER = importlib.machinery.SourceFileLoader("pkgsync_appindicator", str(MODULE_PATH))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
appindicator = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(appindicator)


class FakeProcess:
    def __init__(self, **info):
        self.info = info


class PkgSyncIndicatorTest(unittest.TestCase):
    def setUp(self):
        IDLE_CALLS.clear()
        TIMEOUT_CALLS.clear()
        NOTIFICATIONS.clear()
        appindicator.psutil.process_iter = lambda attrs: iter(())
        self.app = object.__new__(appindicator.PkgSyncIndicator)
        self.app.running = True
        self.app.pkgsync_start = None
        self.app.was_running = False
        self.app.first_run_done = False
        self.app.label_update_id = None
        self.app.last_duration = "00:00"
        self.app.notification_shown = False

    def test_process_detection_requires_an_exact_invocation(self):
        valid = FakeProcess(
            exe="/usr/bin/bash",
            cmdline=["/bin/bash", appindicator.PKGSYNC_PATH, "-f"],
            name="bash",
            create_time=1700000000.0,
            status="running",
        )
        processes = [
            FakeProcess(
                exe="/usr/bin/less",
                cmdline=["less", appindicator.PKGSYNC_PATH],
                name="less",
                create_time=1.0,
                status="running",
            ),
            FakeProcess(
                exe="/usr/sbin/pkgsync-helper",
                cmdline=[],
                name="pkgsync-helper",
                create_time=2.0,
                status="running",
            ),
            FakeProcess(
                exe="",
                cmdline=None,
                name="other",
                create_time=3.0,
                status="running",
            ),
            FakeProcess(
                exe="",
                cmdline=["pkgsync"],
                name="pkgsync",
                create_time=4.0,
                status=appindicator.psutil.STATUS_ZOMBIE,
            ),
            valid,
        ]
        appindicator.psutil.process_iter = lambda attrs: iter(processes)
        self.assertIs(self.app.find_pkgsync_process(), valid)

    def test_update_status_uses_process_start_and_schedules_notifications(self):
        proc = FakeProcess(
            exe="/usr/bin/bash",
            cmdline=["bash", appindicator.PKGSYNC_PATH],
            name="bash",
            create_time=1700000000.0,
            status="running",
        )
        appindicator.psutil.process_iter = lambda attrs: iter((proc,))
        self.app.update_status()
        self.assertEqual(
            self.app.pkgsync_start,
            datetime.fromtimestamp(1700000000.0),
        )
        self.assertEqual(self.app.last_duration, "00:00")
        self.assertEqual(len(NOTIFICATIONS), 0)
        self.assertTrue(
            any(callback == self.app.show_running_notification_once for callback, _ in IDLE_CALLS)
        )

        appindicator.psutil.process_iter = lambda attrs: iter(())
        self.app.update_status()
        self.assertTrue(
            any(callback == self.app.show_completed_notification for callback, _ in IDLE_CALLS)
        )
        self.assertEqual(len(NOTIFICATIONS), 0)

    def test_notification_timeout_callbacks_return_false(self):
        self.assertFalse(self.app.show_completed_notification())
        completed = NOTIFICATIONS[-1]
        self.assertNotIn("correctamente", completed.message)
        seconds, callback, args = TIMEOUT_CALLS[-1]
        self.assertEqual(seconds, 5)
        self.assertFalse(callback(*args))
        self.assertTrue(completed.closed)

        self.assertFalse(self.app.show_running_notification_once())
        running = NOTIFICATIONS[-1]
        seconds, callback, args = TIMEOUT_CALLS[-1]
        self.assertEqual(seconds, 10)
        self.assertFalse(callback(*args))
        self.assertTrue(running.closed)


if __name__ == "__main__":
    unittest.main()
