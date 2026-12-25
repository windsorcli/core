"""Tests which sessions a real Mosquitto broker drops when the driver reloads it."""

import copy
import importlib.util
import os
import re
import socket
import struct
import subprocess
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
TIMEOUT = 30

spec = importlib.util.spec_from_file_location("driver_test", os.path.join(HERE, "driver.test.py"))
harness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(harness)
driver = harness.driver

CONNACK, PUBLISH, SUBACK = 0x20, 0x30, 0x90
REFUSED = (0x86, 0x87)


def read(name):
    with open(os.path.join(HERE, name)) as f:
        return f.read()


def docker(*args):
    return subprocess.run(("docker",) + args, check=True, capture_output=True, text=True).stdout.strip()


def field(value):
    data = value.encode()
    return struct.pack("!H", len(data)) + data


class Client:
    """The part of MQTT 5 that the tests use."""

    def __init__(self, port, username, password):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=TIMEOUT)
        self.send(0x10, field("MQTT") + b"\x05\xc2\x00\x3c\x00" + field(username) + field(username) + field(password))
        packet = self.receive()
        self.reason = packet[1][1] if packet and packet[0] == CONNACK else None

    def send(self, kind, body):
        length, remaining = bytearray(), len(body)
        while True:
            remaining, byte = divmod(remaining, 128)
            length.append(byte | (128 if remaining else 0))
            if not remaining:
                break
        self.sock.sendall(bytes([kind]) + bytes(length) + body)

    def receive(self):
        """Returns (type, body), or None when the broker has closed the connection."""
        try:
            head = self.sock.recv(1)
            if not head:
                return None
            length, shift = 0, 0
            while True:
                byte = self.sock.recv(1)[0]
                length += (byte & 127) << shift
                shift += 7
                if not byte & 128:
                    break
            body = b""
            while len(body) < length:
                body += self.sock.recv(length - len(body))
            return head[0] & 0xF0, body
        except ConnectionError:
            return None

    def subscribe(self, topic):
        self.send(0x82, b"\x00\x01\x00" + field(topic) + b"\x00")
        return self.receive()

    def publish(self, topic, payload):
        self.send(PUBLISH, field(topic) + b"\x00" + payload)


class SessionTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        auth, config = os.path.join(tmp.name, "auth"), os.path.join(tmp.name, "config")
        os.mkdir(auth)
        os.mkdir(config)
        claims = [
            harness.claim("app", name, topicRoots=[name], subscribe=[name + "/#"], publish=[name + "/#"])
            for name in ("subject", "bystander")
        ]
        self.api = harness.FakeApi(copy.deepcopy(claims), {"app"})
        self.driver = driver.Driver(self.api, "system-mqtt", auth, tmp.name, [])
        self.container = None
        patcher = mock.patch.object(driver, "reload_broker", self.reload_broker)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.driver.sync()
        self.start_broker(auth, config)
        self.old_password = self.password("subject")
        self.subject = self.session("subject", self.old_password)
        self.bystander = self.session("bystander", self.password("bystander"))

    def start_broker(self, auth, config):
        # The test broker serves only the listener on 1883.
        with open(os.path.join(config, "mosquitto.conf"), "w") as f:
            f.write(read("mosquitto.conf").split("listener 8883")[0])
        image = re.search(r"image: (docker\.io/library/eclipse-mosquitto:\S+)", read("deployment.yaml")).group(1)
        self.container = docker(
            "run",
            "--detach",
            "--user",
            "%d:%d" % (os.getuid(), os.getgid()),
            "--publish",
            "127.0.0.1::1883",
            "--volume",
            auth + ":/mosquitto/auth:ro",
            "--volume",
            config + ":/mosquitto/config:ro",
            "--tmpfs",
            "/mosquitto/data:mode=1777",
            image,
            "mosquitto",
            "-c",
            "/mosquitto/config/mosquitto.conf",
        )
        self.addCleanup(docker, "rm", "--force", self.container)
        self.port = int(docker("port", self.container, "1883/tcp").rsplit(":", 1)[1])

    def reload_broker(self):
        if self.container:
            docker("kill", "--signal", "HUP", self.container)

    def password(self, name):
        return self.api.password("app", "mqtt-user-" + name)

    def connect(self, name, password):
        client = Client(self.port, "app-" + name, password)
        self.addCleanup(client.sock.close)
        return client

    def session(self, name, password):
        """Returns a subscribed client, waiting for the broker to listen."""
        deadline = time.monotonic() + TIMEOUT
        while True:
            try:
                client = self.connect(name, password)
                if client.reason is not None:
                    break
            except OSError:
                pass
            if time.monotonic() > deadline:
                self.fail("broker did not answer:\n" + docker("logs", self.container))
            time.sleep(0.2)
        self.assertEqual(client.reason, 0)
        self.assertEqual(client.subscribe(name + "/#")[0], SUBACK)
        return client

    def assert_subject_dropped(self):
        # None is a closed socket with no DISCONNECT packet before it.
        self.assertIsNone(self.subject.receive())
        self.assertIn(self.connect("subject", self.old_password).reason, REFUSED)

    def assert_bystander_connected(self):
        self.bystander.publish("bystander/ping", b"pong")
        kind, body = self.bystander.receive()
        self.assertEqual(kind, PUBLISH)
        self.assertTrue(body.endswith(b"pong"))

    def test_drops_the_session_of_a_rotated_password(self):
        self.api.claims[0]["metadata"]["annotations"] = {driver.ROTATE_ANNOTATION: "1"}
        self.driver.sync()
        self.assert_subject_dropped()
        self.assertEqual(self.connect("subject", self.password("subject")).reason, 0)
        self.assert_bystander_connected()

    def test_drops_the_session_of_a_deleted_user(self):
        del self.api.claims[0]
        self.driver.sync()
        self.assert_subject_dropped()
        self.assert_bystander_connected()

    def test_gives_a_connected_borrow_all_user_the_filters_of_a_new_exporter(self):
        self.api.claims[1]["spec"]["borrowAll"] = True
        self.driver.sync()
        exports = {"borrowers": [{"namespace": "app", "subscribe": ["exporter/state"]}]}
        self.api.claims.append(
            harness.claim("app", "exporter", topicRoots=["exporter"], publish=["exporter/#"], exports=exports)
        )
        self.driver.sync()
        deadline = time.monotonic() + TIMEOUT
        while (exporter := self.connect("exporter", self.password("exporter"))).reason != 0:
            if time.monotonic() > deadline:
                self.fail("broker refused the exporter:\n" + docker("logs", self.container))
            time.sleep(0.2)
        self.assertEqual(self.bystander.subscribe("exporter/#")[0], SUBACK)
        exporter.publish("exporter/private", b"hidden")
        exporter.publish("exporter/state", b"on")
        kind, body = self.bystander.receive()
        self.assertEqual(kind, PUBLISH)
        self.assertTrue(body.endswith(b"on"))
        self.assert_bystander_connected()


if __name__ == "__main__":
    unittest.main()
