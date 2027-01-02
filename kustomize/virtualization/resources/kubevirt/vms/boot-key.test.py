import importlib.util
import pathlib
import socket
import struct
import threading
import unittest
import unittest.mock
from datetime import datetime, timedelta, timezone

spec = importlib.util.spec_from_file_location("boot_key", pathlib.Path(__file__).with_name("boot-key.py"))
boot_key = importlib.util.module_from_spec(spec)
spec.loader.exec_module(boot_key)
boot_key.log = lambda message: None
boot_key.time.sleep = lambda seconds: None

MIB = 1024 * 1024
STARTED = datetime(2027, 1, 1, 12, 0, 0, tzinfo=timezone.utc)
RUNNING = {
    "status": {
        "phase": "Running",
        "phaseTransitionTimestamps": [
            {"phase": "Scheduled", "phaseTransitionTimestamp": "2027-01-01T11:59:50Z"},
            {"phase": "Running", "phaseTransitionTimestamp": "2027-01-01T12:00:00Z"},
        ],
    }
}


class FakeKeyboard:
    """Records each key, and fails while the cluster refuses VNC sessions."""

    def __init__(self, cluster):
        self.cluster = cluster

    def press(self, key):
        if self.cluster.drops > 0:
            self.cluster.drops -= 1
            raise BrokenPipeError("closed")
        self.cluster.keys.append(key)

    def close(self):
        pass


class FakeCluster:
    """A VM whose disk reads follow a list. The last entry repeats."""

    def __init__(self, reads=(0,), marked=None, refused=0, drops=0, vmis=(RUNNING,), errors=()):
        self.reads = list(reads)
        self.marked = marked
        self.refused = refused
        self.drops = drops
        self.vmis = list(vmis)
        self.errors = list(errors)
        self.keys = []
        self.sessions = 0
        self.resets = 0

    def disk(self):
        return "disk-uid"

    def marked_disk(self):
        if self.errors:
            raise self.errors.pop(0)
        return self.marked

    def mark(self):
        self.marked = self.disk()

    def vmi(self):
        return self.vmis.pop(0) if len(self.vmis) > 1 else self.vmis[0]

    def disk_reads(self):
        return self.reads.pop(0) if len(self.reads) > 1 else self.reads[0]

    def reset(self):
        self.resets += 1

    def keyboard(self):
        if self.refused > 0:
            self.refused -= 1
            raise ConnectionError("refused")
        self.sessions += 1
        return FakeKeyboard(self)


def run(cluster, age):
    return boot_key.run(cluster, now=lambda: STARTED + timedelta(seconds=age))


class RunTest(unittest.TestCase):
    def test_marked_disk_exits_at_once(self):
        cluster = FakeCluster(marked="disk-uid")
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual((cluster.keys, cluster.sessions, cluster.resets), ([], 0, 0))

    def test_api_errors_at_the_start_are_retried(self):
        errors = [OSError("no route"), boot_key.http.client.IncompleteRead(b""), RuntimeError("503")]
        cluster = FakeCluster(marked="disk-uid", errors=errors)
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual((cluster.errors, cluster.keys), ([], []))

    def test_replaced_disk_gets_the_key(self):
        cluster = FakeCluster(reads=[0, 40 * MIB], marked="old-uid")
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual(cluster.keys, [boot_key.KEY_UP])
        self.assertEqual(cluster.marked, "disk-uid")

    def test_presses_until_the_guest_boots(self):
        cluster = FakeCluster(reads=[0, 0, 32 * MIB, 32 * MIB + 1])
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual((len(cluster.keys), cluster.sessions, cluster.resets), (3, 1, 0))

    def test_waits_for_the_guest_to_run(self):
        cluster = FakeCluster(reads=[0, 40 * MIB], vmis=[None, {"status": {"phase": "Scheduling"}}, RUNNING])
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual(len(cluster.keys), 1)

    def test_late_job_resets_the_guest(self):
        cluster = FakeCluster(reads=[None, MIB, MIB, 40 * MIB])
        self.assertEqual(run(cluster, 60), 0)
        self.assertEqual((cluster.resets, len(cluster.keys)), (1, 1))

    def test_late_job_leaves_a_booted_guest_alone(self):
        cluster = FakeCluster(reads=[40 * MIB])
        self.assertEqual(run(cluster, 60), 0)
        self.assertEqual((cluster.resets, cluster.keys, cluster.marked), (0, [], "disk-uid"))

    def test_unknown_disk_reads_fail_ahead_of_the_reset(self):
        cluster = FakeCluster(reads=[None])
        with self.assertRaises(RuntimeError):
            run(cluster, 60)
        self.assertEqual((cluster.resets, cluster.keys, cluster.marked), (0, [], None))

    def test_old_guest_is_only_marked(self):
        cluster = FakeCluster()
        self.assertEqual(run(cluster, 120), 0)
        self.assertEqual((cluster.resets, cluster.keys, cluster.marked), (0, [], "disk-uid"))

    def test_opens_a_new_session_after_an_error(self):
        cluster = FakeCluster(reads=[0, 0, 0, 0, 40 * MIB], refused=2, drops=1)
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual((len(cluster.keys), cluster.sessions), (1, 2))

    def test_no_session_fails_the_job(self):
        cluster = FakeCluster(refused=boot_key.PRESSES)
        self.assertEqual(run(cluster, 5), 1)
        self.assertIsNone(cluster.marked)

    def test_blank_guest_gets_every_press(self):
        cluster = FakeCluster(reads=[None])
        self.assertEqual(run(cluster, 5), 0)
        self.assertEqual(len(cluster.keys), boot_key.PRESSES)


class ReadBytesTest(unittest.TestCase):
    METRICS = """# TYPE kubevirt_vmi_storage_read_traffic_bytes_total counter
kubevirt_vmi_storage_read_traffic_bytes_total{drive="vda",name="win11",namespace="vms",node="n1"} 1.048576e+06
kubevirt_vmi_storage_read_traffic_bytes_total{drive="sda",name="win11",namespace="vms",node="n1"} 24
kubevirt_vmi_storage_read_traffic_bytes_total{drive="vda",name="win11",namespace="other",node="n1"} 7
kubevirt_vmi_storage_read_traffic_bytes_total{drive="vda",name="win11-b",namespace="vms",node="n1"} 9
kubevirt_vmi_storage_write_traffic_bytes_total{drive="vda",name="win11",namespace="vms",node="n1"} 5
"""

    def test_adds_the_drives_of_one_vm(self):
        self.assertEqual(boot_key.read_bytes(self.METRICS, "vms", "win11"), MIB + 24)

    def test_absent_vm_is_unknown(self):
        self.assertIsNone(boot_key.read_bytes(self.METRICS, "vms", "missing"))


class TlsContextTest(unittest.TestCase):
    def test_minimum_is_tls_1_2_with_verification(self):
        context = boot_key.tls_context()
        self.assertEqual(context.minimum_version, boot_key.ssl.TLSVersion.TLSv1_2)
        self.assertEqual(context.verify_mode, boot_key.ssl.CERT_REQUIRED)
        self.assertTrue(context.check_hostname)


class ScrapeTest(unittest.TestCase):
    def test_cut_off_response_is_empty(self):
        cluster = boot_key.Cluster.__new__(boot_key.Cluster)
        cluster.metrics_context = None
        error = boot_key.http.client.IncompleteRead(b"")
        with unittest.mock.patch.object(boot_key.urllib.request, "urlopen", side_effect=error):
            self.assertEqual(cluster.scrape("10.0.0.1"), "")


class FakeConsole(threading.Thread):
    """The server side of a vnc subresource. It collects what the client sends after the handshake."""

    def __init__(self, sock, status="101 Switching Protocols", security=b"\x01"):
        super().__init__(daemon=True)
        self.sock = sock
        self.file = sock.makefile("rb")
        self.status = status
        self.security = security
        self.request = []
        self.events = b""

    def frame(self, data, opcode=2):
        if len(data) < 126:
            head = bytes([0x80 | opcode, len(data)])
        else:
            head = bytes([0x80 | opcode, 126]) + struct.pack(">H", len(data))
        self.sock.sendall(head + data)

    def receive(self):
        head = self.file.read(2)
        if len(head) < 2:
            return b""
        mask = self.file.read(4)
        return bytes(b ^ mask[i % 4] for i, b in enumerate(self.file.read(head[1] & 0x7F)))

    def run(self):
        while line := self.file.readline().strip():
            self.request.append(line.decode())
        self.sock.sendall(("HTTP/1.1 %s\r\n\r\n" % self.status).encode())
        if not self.status.startswith("101"):
            return
        self.frame(b"RFB 0")
        self.frame(b"", opcode=9)
        self.frame(b"03.008\n" + bytes([len(self.security)]) + self.security)
        self.receive()
        if b"\x01" not in self.security:
            return
        self.receive()
        self.frame(b"\x00" * 4)
        self.receive()
        name = b"n" * 200
        self.frame(b"\x00" * 20 + struct.pack(">I", len(name)) + name)
        while data := self.receive():
            self.events += data


class KeyboardTest(unittest.TestCase):
    def connect(self, **kwargs):
        client, server = socket.socketpair()
        self.addCleanup(server.close)
        self.addCleanup(client.close)
        client.settimeout(5)
        console = FakeConsole(server, **kwargs)
        console.start()
        self.client = client
        return console, lambda: boot_key.Keyboard(client, "api:443", "/vnc", "secret")

    def test_press_sends_the_key_down_and_up(self):
        console, connect = self.connect()
        keyboard = connect()
        keyboard.press(boot_key.KEY_UP)
        keyboard.close()
        console.join(5)
        self.assertEqual(console.request[0], "GET /vnc HTTP/1.1")
        self.assertIn("Authorization: Bearer secret", console.request)
        self.assertEqual(console.events, b"\x04\x01\x00\x00\x00\x00\xff\x52\x04\x00\x00\x00\x00\x00\xff\x52")

    def test_refused_upgrade_is_an_error(self):
        _, connect = self.connect(status="403 Forbidden")
        with self.assertRaisesRegex(ConnectionError, "403"):
            connect()
        self.assertEqual(self.client.fileno(), -1)

    def test_password_is_an_error(self):
        _, connect = self.connect(security=b"\x02")
        with self.assertRaisesRegex(ConnectionError, "password"):
            connect()
        self.assertEqual(self.client.fileno(), -1)


if __name__ == "__main__":
    unittest.main()
