"""Moves this node's declared PCI devices between their host driver and vfio-pci as KubeVirt VMs ask for them."""

import json
import os
import re
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

VMIS_PATH = "/apis/kubevirt.io/v1/virtualmachineinstances"
PODS_PATH = "/api/v1/pods"
OPERANDS_LABEL = "nvidia.com/gpu.deploy.operands"
OWNER_LABEL = "virtualization.windsorcli.dev/operands-owner"
GPU_RESOURCE = "nvidia.com/gpu"
NVIDIA_VENDOR = "10de"
NVIDIA_MAJOR = 195
DISPLAY_CLASS = "0x03"
BRIDGE_CLASS = "0x0604"
VFIO = "vfio-pci"
FINAL_PHASES = ("Succeeded", "Failed")
SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
WATCH_TIMEOUT = 300
RESYNC = 30
REQUEUE = 3
DEBOUNCE = 1.0
HANDLER_WAIT = 120
MERGE_PATCH = "application/merge-patch+json"
CHROOT = "import os, sys; os.chroot(sys.argv[1]); os.chdir('/'); os.execv(sys.argv[2], sys.argv[2:])"


def log(message):
    print(message, flush=True)


def parse_duration(value):
    """Returns the seconds in a duration such as 90s, 5m, or 1h30m."""
    if not re.fullmatch(r"(\d+[hms])+", value):
        raise ValueError("duration %r is not a number of h, m, or s" % value)
    return sum(int(n) * {"h": 3600, "m": 60, "s": 1}[u] for n, u in re.findall(r"(\d+)([hms])", value))


def parse_host_devices(value):
    """Returns the resource name per vendor:device selector in a pciHostDevices JSON list."""
    return {d["pciVendorSelector"].lower(): d["resourceName"] for d in json.loads(value or "[]")}


def requested_resources(vmi):
    devices = vmi.get("spec", {}).get("domain", {}).get("devices", {})
    return {d["deviceName"] for d in (devices.get("hostDevices") or []) + (devices.get("gpus") or [])}


def targets_node(vmi, node):
    scheduled = vmi.get("status", {}).get("nodeName")
    if scheduled:
        return scheduled == node
    return (vmi.get("spec", {}).get("nodeSelector") or {}).get("kubernetes.io/hostname") == node


def wanted_resources(vmis, node):
    """Returns the UIDs of the VMIs that request each resource on the node."""
    wanted = {}
    for vmi in vmis:
        if vmi.get("status", {}).get("phase") in FINAL_PHASES or not targets_node(vmi, node):
            continue
        for resource in requested_resources(vmi):
            wanted.setdefault(resource, set()).add(vmi["metadata"]["uid"])
    return wanted


def pod_requests(pod, resource):
    spec = pod.get("spec", {})
    return any(
        resource in (c.get("resources", {}).get(kind) or {})
        for c in spec.get("containers", []) + spec.get("initContainers", [])
        for kind in ("limits", "requests")
    )


def is_launcher(pod):
    return pod["metadata"].get("labels", {}).get("kubevirt.io") == "virt-launcher"


def is_live(pod):
    return pod.get("status", {}).get("phase") not in FINAL_PHASES


class Host:
    """The PCI devices, device file holders, and nvidia-smi of the node."""

    def __init__(self, sys_dir="/sys", proc_dir="/proc", nvidia_smi="/usr/local/bin/nvidia-smi"):
        self.sys = sys_dir
        self.proc = proc_dir
        self.nvidia_smi = nvidia_smi
        self.pci = os.path.join(sys_dir, "bus", "pci")

    def read(self, path):
        try:
            with open(path) as f:
                return f.read().strip()
        except OSError:
            return ""

    def write(self, path, value):
        with open(path, "w") as f:
            f.write(value)

    def path(self, address, *parts):
        return os.path.join(self.pci, "devices", address, *parts)

    def addresses(self):
        return sorted(os.listdir(os.path.join(self.pci, "devices")))

    def selector(self, address):
        return "%s:%s" % (self.read(self.path(address, "vendor"))[2:], self.read(self.path(address, "device"))[2:])

    def device_class(self, address):
        return self.read(self.path(address, "class"))

    def driver(self, address):
        link = self.path(address, "driver")
        return os.path.basename(os.readlink(link)) if os.path.islink(link) else None

    def override(self, address):
        value = self.read(self.path(address, "driver_override"))
        return "" if value == "(null)" else value

    def group(self, address):
        """Returns the addresses in the IOMMU group of a device."""
        try:
            return tuple(sorted(os.listdir(self.path(address, "iommu_group", "devices"))))
        except FileNotFoundError:
            raise RuntimeError("%s has no IOMMU group" % address)

    def move(self, address, override):
        """Sets driver_override, unbinds the device, and probes it again."""
        self.write(self.path(address, "driver_override"), override or "\n")
        if self.driver(address):
            self.write(self.path(address, "driver", "unbind"), address)
        self.write(os.path.join(self.pci, "drivers_probe"), address)

    def device_numbers(self, address):
        """Returns the (major, minor) of each device file of the PCI device and its VFIO group."""
        files = [os.path.join(root, "dev") for root, _, names in os.walk(os.path.realpath(self.path(address))) if "dev" in names]
        # /dev/vfio/<group> is outside the device's sysfs tree.
        group = self.path(address, "iommu_group")
        if os.path.islink(group):
            files.append(os.path.join(self.sys, "class", "vfio", os.path.basename(os.readlink(group)), "dev"))
        numbers = set()
        for path in files:
            match = re.fullmatch(r"(\d+):(\d+)", self.read(path))
            if match:
                numbers.add((int(match[1]), int(match[2])))
        information = self.read(os.path.join(self.proc, "driver", "nvidia", "gpus", address, "information"))
        minor = re.search(r"Device Minor:\s*(\d+)", information)
        if minor:
            numbers.add((NVIDIA_MAJOR, int(minor[1])))
        return numbers

    def holders(self, addresses):
        """Returns the names of the processes that hold a device file of the devices open."""
        numbers = set().union(*(self.device_numbers(a) for a in addresses))
        found = set()
        for pid in os.listdir(self.proc):
            if not pid.isdigit():
                continue
            fd_dir = os.path.join(self.proc, pid, "fd")
            try:
                for fd in os.listdir(fd_dir):
                    rdev = os.stat(os.path.join(fd_dir, fd)).st_rdev
                    if rdev and (os.major(rdev), os.minor(rdev)) in numbers:
                        found.add("%s(%s)" % (self.read(os.path.join(self.proc, pid, "comm")), pid))
                        break
            except OSError:
                continue
        return sorted(found)

    def persistence(self, address, enabled):
        """Sets NVIDIA persistence mode with the host's nvidia-smi."""
        command = [sys.executable, "-c", CHROOT, os.path.join(self.proc, "1", "root"), self.nvidia_smi, "-i", address, "-pm", str(int(enabled))]
        result = subprocess.run(command, capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError("nvidia-smi -pm %d %s: %s" % (enabled, address, (result.stdout + result.stderr).strip()))


class Api:
    def __init__(self):
        host = os.environ["KUBERNETES_SERVICE_HOST"]
        if ":" in host:
            host = "[%s]" % host
        self.base = "https://%s:%s" % (host, os.environ.get("KUBERNETES_SERVICE_PORT", "443"))
        self.context = ssl.create_default_context(cafile=os.path.join(SA_DIR, "ca.crt"))

    def open(self, method, path, params=None, body=None, content_type="application/json", timeout=30):
        with open(os.path.join(SA_DIR, "token")) as f:
            token = f.read().strip()
        headers = {"Authorization": "Bearer " + token, "Accept": "application/json"}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = content_type
        url = self.base + path + ("?" + urllib.parse.urlencode(params) if params else "")
        request = urllib.request.Request(url, data=data, method=method, headers=headers)
        return urllib.request.urlopen(request, context=self.context, timeout=timeout)

    def request(self, method, path, body=None, content_type="application/json"):
        """Returns (status, object), with no object for 404, 409, and 429."""
        try:
            with self.open(method, path, body=body, content_type=content_type) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as e:
            if e.code in (404, 409, 429):
                return e.code, None
            raise RuntimeError("%s %s: %d %s" % (method, path, e.code, e.read()[:256].decode(errors="replace")))

    def list(self, path, params=None):
        with self.open("GET", path, params=params) as response:
            return json.load(response)["items"]


def watch(api, path, changed):
    """Sets changed on each event at path, reconnecting with backoff."""
    version, backoff = "", 1
    while True:
        try:
            query = {"watch": "1", "allowWatchBookmarks": "true", "timeoutSeconds": WATCH_TIMEOUT}
            if version:
                query["resourceVersion"] = version
            with api.open("GET", path, params=query, timeout=WATCH_TIMEOUT + 30) as response:
                backoff = 1
                for line in response:
                    event = json.loads(line)
                    if event["type"] == "ERROR":
                        version = ""
                        changed.set()
                        break
                    version = event["object"]["metadata"].get("resourceVersion", version)
                    if event["type"] != "BOOKMARK":
                        changed.set()
        except Exception as e:
            log("watch %s: %s" % (path, e))
            version = ""
            time.sleep(backoff)
            backoff = min(backoff * 2, 60)


class Controller:
    def __init__(self, api, host, node, resources, drain_timeout, namespace, clock=time.monotonic):
        self.api = api
        self.host = host
        self.node = node
        self.resources = resources
        self.drain_timeout = drain_timeout
        self.namespace = namespace
        self.clock = clock
        self.node_path = "/api/v1/nodes/" + node
        self.draining = {}
        self.refused = {}
        self.stuck = set()
        self.returning = {}
        self.drivers = {}
        self.handler_deleted = None

    def event(self, reason, message):
        log("%s: %s" % (reason, message))
        now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        body = {
            "apiVersion": "v1",
            "kind": "Event",
            "metadata": {"generateName": "device-handoff.", "namespace": "default"},
            "involvedObject": {"apiVersion": "v1", "kind": "Node", "name": self.node, "uid": self.node},
            "type": "Warning",
            "reason": reason,
            "message": message,
            "source": {"component": "device-handoff", "host": self.node},
            "firstTimestamp": now,
            "lastTimestamp": now,
            "count": 1,
        }
        try:
            self.api.request("POST", "/api/v1/namespaces/default/events", body)
        except Exception as e:
            log("event %s: %s" % (reason, e))

    def declared_groups(self):
        """Returns the resource per declared address for each IOMMU group that has a declared device."""
        groups = {}
        for address in self.host.addresses():
            resource = self.resources.get(self.host.selector(address))
            if resource:
                groups.setdefault(self.host.group(address), {})[address] = resource
        return groups

    def is_nvidia(self, declared):
        return any(self.host.selector(a).startswith(NVIDIA_VENDOR + ":") for a in declared)

    def members(self, group):
        """Returns the addresses of a group that vfio-pci can take."""
        return [a for a in group if not self.host.device_class(a).startswith(BRIDGE_CLASS)]

    def on_vfio(self, address):
        return self.host.driver(address) == VFIO or self.host.override(address) == VFIO

    def pods(self):
        return [p for p in self.api.list(PODS_PATH, {"fieldSelector": "spec.nodeName=" + self.node}) if is_live(p)]

    def set_operands(self, value, owner):
        body = {"metadata": {"labels": {OPERANDS_LABEL: value, OWNER_LABEL: owner}}}
        status, _ = self.api.request("PATCH", self.node_path, body, MERGE_PATCH)
        if status != 200:
            raise RuntimeError("patch Node %s: %d" % (self.node, status))

    def node_object(self):
        status, node = self.api.request("GET", self.node_path)
        if status != 200:
            raise RuntimeError("get Node %s: %d" % (self.node, status))
        return node

    def persistence(self, addresses, enabled):
        for address in addresses:
            if self.host.device_class(address).startswith(DISPLAY_CLASS) and self.host.driver(address) == "nvidia":
                self.host.persistence(address, enabled)

    def restore_persistence(self, addresses):
        try:
            self.persistence(addresses, True)
        except Exception as e:
            log(str(e))

    def restore_operands(self, nvidia):
        """Turns persistence mode on and removes the operands label the controller set."""
        if OWNER_LABEL not in self.node_object()["metadata"].get("labels", {}):
            return
        self.restore_persistence(nvidia)
        self.set_operands(None, None)
        log("removed label %s" % OPERANDS_LABEL)

    def evict(self):
        """Evicts the pods that request a GPU and returns the ones still on the node."""
        remaining = []
        for pod in self.pods():
            if is_launcher(pod) or not pod_requests(pod, GPU_RESOURCE):
                continue
            namespace, name = pod["metadata"]["namespace"], pod["metadata"]["name"]
            remaining.append("pod %s/%s" % (namespace, name))
            if pod["metadata"].get("deletionTimestamp"):
                continue
            body = {"apiVersion": "policy/v1", "kind": "Eviction", "metadata": {"name": name, "namespace": namespace}}
            try:
                status, _ = self.api.request("POST", "/api/v1/namespaces/%s/pods/%s/eviction" % (namespace, name), body)
                log("evict %s/%s: %d" % (namespace, name, status))
            except Exception as e:
                log("evict %s/%s: %s" % (namespace, name, e))
        return remaining

    def to_vm(self, group, declared, uids):
        """Takes one step toward vfio-pci and returns whether the group needs another."""
        members = self.members(group)
        pending = [a for a in members if self.host.driver(a) != VFIO]
        if not pending:
            self.draining.pop(group, None)
            return False
        if self.refused.get(group) == uids:
            return False
        foreign = ["%s (%s)" % (a, self.host.driver(a)) for a in members if a not in declared and self.host.driver(a)]
        if foreign:
            self.refused[group] = uids
            self.event("DeviceGroupRefused", "IOMMU group of %s has undeclared devices with a driver: %s" % (
                ", ".join(sorted(declared)), ", ".join(foreign)))
            return False
        start = self.draining.setdefault(group, self.clock())
        blockers = []
        if self.is_nvidia(declared):
            if self.node_object()["metadata"].get("labels", {}).get(OPERANDS_LABEL) != "false":
                self.set_operands("false", "device-handoff")
                log("set label %s=false" % OPERANDS_LABEL)
            blockers += self.evict()
            try:
                self.persistence(members, False)
            except Exception as e:
                blockers.append(str(e))
        blockers += self.host.holders(members)
        if blockers:
            if self.clock() - start < self.drain_timeout:
                return True
            del self.draining[group]
            self.refused[group] = uids
            if self.is_nvidia(declared):
                self.restore_persistence(members)
            self.event("DeviceDrainTimeout", "%s is still in use: %s" % (
                ", ".join(sorted(declared)), ", ".join(blockers)))
            return False
        for address in pending:
            driver = self.host.driver(address)
            if driver:
                self.drivers[address] = driver
            self.host.move(address, VFIO)
            if self.host.driver(address) != VFIO:
                raise RuntimeError("%s did not bind to %s" % (address, VFIO))
            log("bound %s to %s" % (address, VFIO))
        del self.draining[group]
        return True

    def to_host(self, group, declared, pods):
        """Takes one step toward the host driver and returns whether the group needs another."""
        self.draining.pop(group, None)
        self.refused.pop(group, None)
        bound = [a for a in self.members(group) if self.on_vfio(a)]
        if not bound or group in self.stuck:
            self.returning.pop(group, None)
            return False
        if any(is_launcher(p) and pod_requests(p, r) for p in pods for r in declared.values()):
            return True
        holders = self.host.holders(bound)
        if holders:
            if self.returning.get(group) != holders:
                self.returning[group] = holders
                log("%s stays on %s while held by %s" % (", ".join(sorted(declared)), VFIO, ", ".join(holders)))
            return True
        self.returning.pop(group, None)
        for address in bound:
            self.host.move(address, "")
            if self.host.driver(address) is None and self.drivers.get(address):
                self.host.move(address, VFIO)
                self.stuck.add(group)
                self.event("DeviceReturnFailed", "%s did not bind back to %s and stays on %s" % (
                    address, self.drivers[address], VFIO))
                return False
            log("returned %s to %s" % (address, self.host.driver(address) or "no driver"))
        return False

    def publish(self, groups, wanted):
        """Restarts virt-handler while a wanted device is missing from the node allocatable."""
        bound = {}
        for declared in groups.values():
            for address, resource in declared.items():
                if resource in wanted and self.host.driver(address) == VFIO:
                    bound[resource] = bound.get(resource, 0) + 1
        if not bound:
            return False
        allocatable = self.node_object().get("status", {}).get("allocatable", {})
        if all(int(allocatable.get(r, "0")) >= n for r, n in bound.items()):
            self.handler_deleted = None
            return False
        if self.handler_deleted is not None and self.clock() - self.handler_deleted < HANDLER_WAIT:
            return True
        path = "/api/v1/namespaces/%s/pods" % self.namespace
        selector = {"labelSelector": "kubevirt.io=virt-handler", "fieldSelector": "spec.nodeName=" + self.node}
        for pod in self.api.list(path, selector):
            self.api.request("DELETE", "%s/%s" % (path, pod["metadata"]["name"]))
            log("deleted pod %s" % pod["metadata"]["name"])
        self.handler_deleted = self.clock()
        return True

    def sync(self):
        """Reconciles every declared device and returns whether a move is still in progress."""
        groups = self.declared_groups()
        if not groups:
            return False
        wanted = wanted_resources(self.api.list(VMIS_PATH), self.node)
        pods = self.pods()
        busy = False
        nvidia, nvidia_in_use = [], False
        for group, declared in groups.items():
            uids = set().union(*(wanted.get(r, set()) for r in declared.values()))
            try:
                if uids:
                    self.stuck.discard(group)
                    busy = self.to_vm(group, declared, uids) or busy
                else:
                    busy = self.to_host(group, declared, pods) or busy
            except Exception as e:
                log("%s: %s" % (", ".join(sorted(declared)), e))
                busy = True
            if self.is_nvidia(declared):
                members = self.members(group)
                nvidia += members
                if (uids and self.refused.get(group) != uids) or any(self.on_vfio(a) for a in members):
                    nvidia_in_use = True
        if nvidia and not nvidia_in_use:
            self.restore_operands(nvidia)
        return self.publish(groups, wanted) or busy


def main():
    controller = Controller(
        Api(),
        Host(nvidia_smi=os.environ.get("NVIDIA_SMI", "/usr/local/bin/nvidia-smi")),
        os.environ["NODE_NAME"],
        parse_host_devices(os.environ.get("HOST_DEVICES", "")),
        parse_duration(os.environ.get("DRAIN_TIMEOUT", "5m")),
        os.environ["NAMESPACE"],
    )
    changed = threading.Event()
    threading.Thread(target=watch, args=(controller.api, VMIS_PATH, changed), daemon=True).start()
    changed.set()
    wait = RESYNC
    while True:
        changed.wait(wait)
        time.sleep(DEBOUNCE)
        changed.clear()
        try:
            wait = REQUEUE if controller.sync() else RESYNC
        except Exception as e:
            log("sync: %s" % e)
            wait = min(wait * 2, 60)


if __name__ == "__main__":
    sys.exit(main())
