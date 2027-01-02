"""Presses a key in one KubeVirt VM so that the installer on its CD boots, and records the root disk that it did this for."""

import base64
import http.client
import json
import os
import re
import socket
import ssl
import struct
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
METRICS_HOST = "kubevirt-prometheus-metrics.system-virtualization.svc"
METRICS_PORT = 8443
READ_METRIC = "kubevirt_vmi_storage_read_traffic_bytes_total"
# The guest is past the installer prompt after this many bytes of disk reads.
BOOTED_BYTES = 32 * 1024 * 1024
# The guest is past the installer prompt after this many seconds.
BOOTED_AGE = 120
# The prompt can time out in a guest that is older than this many seconds.
PROMPT_AGE = 15
PRESSES = 90
READ_TRIES = 10
# The up arrow passes the prompt and presses no button in Windows Setup.
KEY_UP = 0xFF52
APPLY_PATCH = "application/apply-patch+yaml"


def log(message):
    """Prints a message to the Job's log."""
    print(message, flush=True)


def read_bytes(metrics, namespace, name):
    """Returns the bytes that a VM read from its disks, or None when the metrics do not list the VM."""
    total = None
    for labels, value in re.findall(r"^%s\{(.*)\} (\S+)" % READ_METRIC, metrics, re.M):
        labels = dict(re.findall(r'(\w+)="([^"]*)"', labels))
        if labels.get("namespace") == namespace and labels.get("name") == name:
            total = (total or 0) + float(value)
    return total


def running_since(vmi):
    """Returns the time when the VMI last entered the Running phase, or None when it is in another phase."""
    status = (vmi or {}).get("status", {})
    if status.get("phase") != "Running":
        return None
    times = [
        t["phaseTransitionTimestamp"]
        for t in status.get("phaseTransitionTimestamps", [])
        if t["phase"] == "Running"
    ]
    return datetime.fromisoformat(times[-1]) if times else None


def tls_context(cafile=None):
    """Returns a client context for TLS 1.2 and later that trusts the CA file, or the system CAs without one."""
    context = ssl.create_default_context(cafile=cafile)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    return context


class Cluster:
    """The Kubernetes API and the KubeVirt metrics, as seen by the Job of one VM."""

    def __init__(self, namespace, name):
        """Reads the address and the credentials that Kubernetes gives each pod."""
        self.namespace = namespace
        self.name = name
        self.host = os.environ["KUBERNETES_SERVICE_HOST"]
        self.port = int(os.environ["KUBERNETES_SERVICE_PORT"])
        self.context = tls_context(os.path.join(SA_DIR, "ca.crt"))
        # virt-handler signs its metrics certificate with a CA that this account cannot read.
        self.metrics_context = tls_context()
        self.metrics_context.check_hostname = False
        self.metrics_context.verify_mode = ssl.CERT_NONE
        self.metrics_address = None

    def token(self):
        """Returns the current ServiceAccount token."""
        with open(os.path.join(SA_DIR, "token")) as f:
            return f.read().strip()

    def authority(self):
        """Returns the host and port of the API server, with brackets around an IPv6 address."""
        return "%s:%d" % ("[%s]" % self.host if ":" in self.host else self.host, self.port)

    def request(self, method, path, body=None, content_type="application/json"):
        """Returns the body of an API response, or None when the object does not exist."""
        request = urllib.request.Request(
            "https://%s%s" % (self.authority(), path),
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": "Bearer " + self.token(), "Content-Type": content_type},
        )
        try:
            with urllib.request.urlopen(request, context=self.context, timeout=10) as response:
                return response.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            raise RuntimeError("%s %s: %d %s" % (method, path, e.code, e.read().decode(errors="replace"))) from e

    def get(self, path):
        """Returns an API object, or None when it does not exist."""
        body = self.request("GET", path)
        return None if body is None else json.loads(body)

    def vmi(self):
        """Returns the VirtualMachineInstance, or None before the VM starts."""
        return self.get("/apis/kubevirt.io/v1/namespaces/%s/virtualmachineinstances/%s" % (self.namespace, self.name))

    def subresource(self, name):
        """Returns the path of a subresource of the VMI."""
        return "/apis/subresources.kubevirt.io/v1/namespaces/%s/virtualmachineinstances/%s/%s" % (
            self.namespace,
            self.name,
            name,
        )

    def disk(self):
        """Returns the UID of the root disk's claim, or None before CDI creates it."""
        claim = self.get("/api/v1/namespaces/%s/persistentvolumeclaims/%s-root" % (self.namespace, self.name))
        return claim and claim["metadata"]["uid"]

    def marker_path(self):
        """Returns the path of the ConfigMap that records the root disk."""
        return "/api/v1/namespaces/%s/configmaps/%s-boot-key" % (self.namespace, self.name)

    def marked_disk(self):
        """Returns the root disk UID in the ConfigMap, or None when there is no record."""
        marker = self.get(self.marker_path())
        return ((marker or {}).get("data") or {}).get("disk")

    def mark(self):
        """Records the current root disk. An apply creates the ConfigMap under a name that RBAC can check."""
        marker = {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": self.name + "-boot-key", "namespace": self.namespace},
            "data": {"disk": self.disk()},
        }
        self.request("PATCH", self.marker_path() + "?fieldManager=boot-key&force=true", marker, APPLY_PATCH)

    def reset(self):
        """Resets the guest, which shows the installer prompt again."""
        self.request("PUT", self.subresource("reset"))

    def scrape(self, address):
        """Returns the metrics of one KubeVirt pod, or an empty string when it does not answer."""
        host = "[%s]" % address if ":" in address else address
        try:
            url = "https://%s:%d/metrics" % (host, METRICS_PORT)
            with urllib.request.urlopen(url, context=self.metrics_context, timeout=2) as response:
                return response.read().decode()
        except (OSError, http.client.HTTPException):
            return ""

    def disk_reads(self):
        """Returns the bytes that the guest read from its disks, or None when no virt-handler reports them."""
        if self.metrics_address:
            addresses = [self.metrics_address]
        else:
            try:
                found = socket.getaddrinfo(METRICS_HOST, METRICS_PORT, type=socket.SOCK_STREAM)
            except OSError:
                return None
            addresses = sorted({info[4][0] for info in found})
        # Scrapes the pods in parallel.
        with ThreadPoolExecutor(max_workers=32) as pool:
            scrapes = list(pool.map(self.scrape, addresses))
        for address, metrics in zip(addresses, scrapes):
            total = read_bytes(metrics, self.namespace, self.name)
            if total is not None:
                self.metrics_address = address
                return total
        self.metrics_address = None
        return None

    def keyboard(self):
        """Opens the VNC console of the guest. KubeVirt closes the session of any other viewer."""
        token = self.token()
        with socket.create_connection((self.host, self.port), timeout=3) as raw:
            # wrap_socket takes the connection over from the raw socket.
            sock = self.context.wrap_socket(raw, server_hostname=self.host)
        return Keyboard(sock, self.authority(), self.subresource("vnc"), token)


class Keyboard:
    """A VNC client that only sends keys, over the WebSocket of KubeVirt's vnc subresource."""

    def __init__(self, sock, host, path, token):
        """Opens a VNC session on the connection, and closes the connection when that fails."""
        self.sock = sock
        self.file = sock.makefile("rb")
        self.buffer = b""
        try:
            self.upgrade(host, path, token)
            self.handshake()
        except BaseException:
            self.close()
            raise

    def handshake(self):
        """Completes the RFB 3.8 handshake."""
        self.read(12)
        self.write(b"RFB 003.008\n")
        count = self.read(1)[0]
        # Security type 1 is None: KubeVirt authorizes the WebSocket.
        if 1 not in self.read(count):
            raise ConnectionError("the VNC server asks for a password")
        self.write(b"\x01")
        if self.read(4) != b"\x00\x00\x00\x00":
            raise ConnectionError("the VNC server refused the session")
        # Shares the display with other VNC clients.
        self.write(b"\x01")
        length = struct.unpack(">I", self.read(24)[20:])[0]
        self.read(length)

    def upgrade(self, host, path, token):
        """Upgrades the HTTP connection to a WebSocket."""
        lines = [
            "GET %s HTTP/1.1" % path,
            "Host: " + host,
            "Authorization: Bearer " + token,
            "Connection: Upgrade",
            "Upgrade: websocket",
            "Sec-WebSocket-Version: 13",
            "Sec-WebSocket-Key: " + base64.b64encode(os.urandom(16)).decode(),
            "Sec-WebSocket-Protocol: plain.kubevirt.io",
        ]
        self.sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
        status = self.file.readline().decode(errors="replace").strip()
        while self.file.readline().strip():
            pass
        if status.split(" ")[1:2] != ["101"]:
            raise ConnectionError("the vnc subresource answered %r" % status)

    def exactly(self, size):
        """Returns the next bytes of the connection."""
        data = self.file.read(size)
        if len(data) < size:
            raise ConnectionError("the VNC session closed")
        return data

    def read(self, size):
        """Returns the next bytes of the VNC stream, which can span WebSocket frames."""
        while len(self.buffer) < size:
            head, length = self.exactly(2)
            length &= 0x7F
            if length == 126:
                length = struct.unpack(">H", self.exactly(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self.exactly(8))[0]
            payload = self.exactly(length)
            opcode = head & 0x0F
            if opcode == 8:
                raise ConnectionError("the VNC session closed")
            # Opcodes 0 to 2 carry data, and the others are control frames.
            if opcode <= 2:
                self.buffer += payload
        data, self.buffer = self.buffer[:size], self.buffer[size:]
        return data

    def write(self, data):
        """Sends up to 125 bytes as one masked WebSocket frame."""
        mask = os.urandom(4)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
        self.sock.sendall(bytes([0x82, 0x80 | len(data)]) + mask + masked)

    def press(self, key):
        """Presses and releases a key."""
        self.write(struct.pack(">BBHI", 4, 1, 0, key))
        time.sleep(0.05)
        self.write(struct.pack(">BBHI", 4, 0, 0, key))

    def close(self):
        """Closes the connection."""
        self.file.close()
        self.sock.close()


def retry(read):
    """Returns the result of an API read, and repeats the read once a second while it fails."""
    while True:
        try:
            return read()
        except (OSError, http.client.HTTPException, RuntimeError) as e:
            log("read from the API: %s" % e)
        time.sleep(1)


def wait_running(cluster):
    """Returns the time when the guest started, and waits for the DataVolume imports that come first."""
    while True:
        since = running_since(retry(cluster.vmi))
        if since:
            return since
        time.sleep(5)


def booted(cluster):
    """Returns whether the guest is past the installer prompt, or None when its disk reads are unknown."""
    total = cluster.disk_reads()
    if total is None:
        return None
    log("the guest read %d bytes from its disks" % total)
    return total > BOOTED_BYTES


def booted_before_reset(cluster):
    """Returns whether the guest is past the prompt, and raises an error when its disk reads stay unknown."""
    for _ in range(READ_TRIES):
        past = booted(cluster)
        if past is not None:
            return past
        time.sleep(1)
    raise RuntimeError("no virt-handler reports the disk reads of the guest")


def press_until_booted(cluster):
    """Presses the key once a second until the guest boots. Returns whether the guest booted or took a key."""
    keyboard = None
    sent = False
    try:
        for _ in range(PRESSES):
            if booted(cluster):
                return True
            try:
                keyboard = keyboard or cluster.keyboard()
                keyboard.press(KEY_UP)
                log("pressed the key")
                sent = True
            except OSError as e:
                log("press the key: %s" % e)
                if keyboard:
                    keyboard.close()
                keyboard = None
            time.sleep(1)
    finally:
        if keyboard:
            keyboard.close()
    return sent


def run(cluster, now=lambda: datetime.now(timezone.utc)):
    """Gets a new root disk past the installer prompt once. Returns the exit code of the Job."""
    disk = retry(cluster.disk)
    if disk and retry(cluster.marked_disk) == disk:
        log("the key was already pressed for this root disk")
        return 0
    age = (now() - wait_running(cluster)).total_seconds()
    if age < BOOTED_AGE:
        if age > PROMPT_AGE:
            if booted_before_reset(cluster):
                cluster.mark()
                return 0
            log("reset the guest to show the prompt again")
            cluster.reset()
        if not press_until_booted(cluster):
            log("the guest took no key")
            return 1
    cluster.mark()
    return 0


if __name__ == "__main__":
    sys.exit(run(Cluster(os.environ["NAMESPACE"], os.environ["NAME"])))
