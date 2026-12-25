import importlib.util
import os
import pathlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("handoff", pathlib.Path(__file__).with_name("handoff.py"))
handoff = importlib.util.module_from_spec(spec)
spec.loader.exec_module(handoff)
handoff.log = lambda message: None

GPU = "0000:01:00.0"
AUDIO = "0000:01:00.1"
BRIDGE = "0000:00:01.0"
RESOURCES = {"10de:2571": "nvidia.com/RTX_A2000", "10de:228e": "nvidia.com/RTX_A2000_Audio"}


class FakeHost(handoff.Host):
    """A sysfs tree whose writes behave like the kernel's."""

    def __init__(self, root):
        super().__init__(os.path.join(root, "sys"), os.path.join(root, "proc"))
        os.makedirs(os.path.join(self.pci, "devices"))
        os.makedirs(self.proc)
        self.natural = {}
        self.broken = set()
        self.held = []
        self.persisted = []
        self.writes = []

    def add(self, address, vendor, device, driver, group="1", pci_class="0x030000"):
        for name, value in (("vendor", "0x" + vendor), ("device", "0x" + device), ("class", pci_class)):
            self.put(self.path(address, name), value)
        members = os.path.join(self.sys, "groups", group, "devices")
        os.makedirs(members, exist_ok=True)
        os.symlink(self.path(address), os.path.join(members, address))
        os.symlink(os.path.join(self.sys, "groups", group), self.path(address, "iommu_group"))
        self.natural[address] = driver
        self.set_driver(address, driver)

    def put(self, path, value):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(value)

    def set_driver(self, address, driver):
        link = self.path(address, "driver")
        if os.path.islink(link):
            os.unlink(link)
        if driver:
            target = os.path.join(self.pci, "drivers", driver)
            os.makedirs(target, exist_ok=True)
            os.symlink(target, link)

    def write(self, path, value):
        self.writes.append((os.path.relpath(path, self.pci), value))
        if path.endswith("driver_override"):
            self.put(path, value.strip() or "(null)")
        elif path.endswith("unbind"):
            self.set_driver(value, None)
        elif path.endswith("drivers_probe"):
            override = self.override(value)
            natural = None if value in self.broken else self.natural[value]
            self.set_driver(value, override or natural)

    def holders(self, addresses):
        return list(self.held)

    def persistence(self, address, enabled):
        self.persisted.append((address, enabled))


class FakeApi:
    def __init__(self):
        self.vmis = []
        self.pods = []
        self.handlers = ["virt-handler-a"]
        self.labels = {}
        self.allocatable = {}
        self.events = []
        self.evicted = []
        self.deleted = []

    def list(self, path, params=None):
        if path == handoff.VMIS_PATH:
            return self.vmis
        if path == handoff.PODS_PATH:
            return self.pods
        return [{"metadata": {"name": n}} for n in self.handlers]

    def request(self, method, path, body=None, content_type=None):
        if path.startswith("/api/v1/nodes/"):
            if method == "PATCH":
                for label, value in body["metadata"]["labels"].items():
                    if value is None:
                        self.labels.pop(label, None)
                    else:
                        self.labels[label] = value
                return 200, {}
            return 200, {"metadata": {"labels": dict(self.labels)}, "status": {"allocatable": dict(self.allocatable)}}
        if path.endswith("/eviction"):
            self.evicted.append(body["metadata"]["name"])
            self.pods = [p for p in self.pods if p["metadata"]["name"] != body["metadata"]["name"]]
            return 201, {}
        if path.endswith("/events"):
            self.events.append(body["reason"])
            return 201, {}
        if method == "DELETE":
            self.deleted.append(path.rsplit("/", 1)[1])
            return 200, {}
        raise AssertionError((method, path))


DISABLED = {handoff.OPERANDS_LABEL: "false", handoff.OWNER_LABEL: "device-handoff"}


def vmi(uid="a", node="node-1", phase="Scheduling", resource="nvidia.com/RTX_A2000", scheduled=False):
    spec = {"domain": {"devices": {"hostDevices": [{"name": "gpu", "deviceName": resource}]}}}
    status = {"phase": phase}
    if scheduled:
        status["nodeName"] = node
    else:
        spec["nodeSelector"] = {"kubernetes.io/hostname": node}
    return {"metadata": {"uid": uid}, "spec": spec, "status": status}


def pod(name, resource="nvidia.com/gpu", launcher=False):
    labels = {"kubevirt.io": "virt-launcher"} if launcher else {}
    return {
        "metadata": {"name": name, "namespace": "default", "labels": labels},
        "spec": {"containers": [{"resources": {"limits": {resource: "1"}}}]},
        "status": {"phase": "Running"},
    }


class Case(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.host = FakeHost(directory.name)
        self.host.add(GPU, "10de", "2571", "nvidia")
        self.host.add(AUDIO, "10de", "228e", "snd_hda_intel", pci_class="0x040300")
        self.api = FakeApi()
        self.now = 0
        self.controller = handoff.Controller(
            self.api, self.host, "node-1", dict(RESOURCES), 300, "system-virtualization", clock=lambda: self.now
        )

    def drivers(self):
        return self.host.driver(GPU), self.host.driver(AUDIO)


class ParseTest(unittest.TestCase):
    def test_duration(self):
        self.assertEqual(handoff.parse_duration("1h2m3s"), 3723)
        with self.assertRaises(ValueError):
            handoff.parse_duration("5")

    def test_host_devices(self):
        value = '[{"pciVendorSelector":"10DE:2571","resourceName":"nvidia.com/A"}]'
        self.assertEqual(handoff.parse_host_devices(value), {"10de:2571": "nvidia.com/A"})


class WantedTest(unittest.TestCase):
    def test_scheduled_or_selected_node(self):
        vmis = [vmi("a"), vmi("b", scheduled=True), vmi("c", node="node-2"), vmi("d", phase="Succeeded")]
        self.assertEqual(handoff.wanted_resources(vmis, "node-1"), {"nvidia.com/RTX_A2000": {"a", "b"}})


class HolderTest(unittest.TestCase):
    def test_numbers_come_from_sysfs_and_the_nvidia_minor(self):
        with tempfile.TemporaryDirectory() as root:
            host = FakeHost(root)
            host.add(GPU, "10de", "2571", "nvidia")
            host.put(host.path(GPU, "drm", "card0", "dev"), "226:0")
            host.put(os.path.join(host.proc, "driver", "nvidia", "gpus", GPU, "information"), "Device Minor: \t 2\n")
            self.assertEqual(host.device_numbers(GPU), {(226, 0), (195, 2)})

    def test_finds_a_process_that_holds_the_vfio_group(self):
        with tempfile.TemporaryDirectory() as root:
            host = FakeHost(root)
            host.add(GPU, "10de", "2571", "vfio-pci", group="7")
            rdev = os.stat(os.devnull).st_rdev
            host.put(os.path.join(host.sys, "class", "vfio", "7", "dev"), "%d:%d" % (os.major(rdev), os.minor(rdev)))
            host.put(os.path.join(host.proc, "42", "comm"), "qemu-kvm\n")
            os.makedirs(os.path.join(host.proc, "42", "fd"))
            os.symlink(os.devnull, os.path.join(host.proc, "42", "fd", "3"))
            self.assertEqual(handoff.Host.holders(host, [GPU]), ["qemu-kvm(42)"])


class ToVmTest(Case):
    def test_drains_and_binds_the_group(self):
        self.api.vmis = [vmi()]
        self.api.pods = [pod("ollama"), pod("launcher", launcher=True)]
        self.assertTrue(self.controller.sync())
        self.assertEqual(self.api.labels, DISABLED)
        self.assertEqual(self.api.evicted, ["ollama"])
        self.assertEqual(self.drivers(), ("nvidia", "snd_hda_intel"))
        self.controller.sync()
        self.assertEqual(self.drivers(), ("vfio-pci", "vfio-pci"))
        self.assertIn((GPU, False), self.host.persisted)
        self.assertNotIn((AUDIO, False), self.host.persisted)

    def test_restarts_virt_handler_until_the_resource_is_allocatable(self):
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.controller.sync()
        self.assertEqual(self.api.deleted, ["virt-handler-a"])
        self.api.allocatable = {"nvidia.com/RTX_A2000": "1"}
        self.assertFalse(self.controller.sync())
        self.assertEqual(self.api.deleted, ["virt-handler-a"])

    def test_waits_while_a_process_holds_the_device(self):
        self.api.vmis = [vmi()]
        self.host.held = ["nvidia-persistenced(10)"]
        self.assertTrue(self.controller.sync())
        self.assertEqual(self.drivers(), ("nvidia", "snd_hda_intel"))

    def test_drain_timeout_undoes_and_waits_for_a_new_vmi(self):
        self.api.vmis = [vmi()]
        self.host.held = ["app(10)"]
        self.controller.sync()
        self.now = 301
        self.controller.sync()
        self.assertEqual(self.api.events, ["DeviceDrainTimeout"])
        self.assertEqual(self.api.labels, {})
        self.assertIn((GPU, True), self.host.persisted)
        self.assertFalse(self.controller.sync())
        self.assertEqual(self.api.labels, {})
        self.host.held = []
        self.api.vmis = [vmi("b")]
        self.controller.sync()
        self.assertEqual(self.drivers(), ("vfio-pci", "vfio-pci"))

    def test_refuses_an_undeclared_group_member_with_a_driver(self):
        self.host.add("0000:01:00.2", "8086", "1234", "xhci_hcd", pci_class="0x0c0330")
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.controller.sync()
        self.assertEqual(self.api.events, ["DeviceGroupRefused"])
        self.assertEqual(self.host.writes, [])
        self.assertEqual(self.api.labels, {})

    def test_leaves_bridges_and_undeclared_devices_alone(self):
        self.host.add(BRIDGE, "8086", "a70d", "pcieport", pci_class="0x060400")
        self.host.add("0000:02:00.0", "8086", "15f3", "igc", group="2", pci_class="0x020000")
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.controller.sync()
        self.assertEqual(self.drivers(), ("vfio-pci", "vfio-pci"))
        written = {value for _, value in self.host.writes}
        self.assertNotIn(BRIDGE, written)
        self.assertEqual(self.host.driver("0000:02:00.0"), "igc")

    def test_drain_timeout_keeps_operands_off_while_another_gpu_is_in_use(self):
        second = "0000:02:00.0"
        self.host.add(second, "10de", "2204", "nvidia", group="2")
        self.controller.resources["10de:2204"] = "nvidia.com/B"
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.api.vmis.append(vmi("b", resource="nvidia.com/B"))
        self.host.held = ["app(10)"]
        self.controller.sync()
        self.now = 301
        self.controller.sync()
        self.assertEqual(self.api.events, ["DeviceDrainTimeout"])
        self.assertEqual(self.api.labels, DISABLED)
        self.assertEqual(self.host.persisted[-1], (second, True))

    def test_keeps_an_operands_label_set_by_hand(self):
        self.api.labels = {handoff.OPERANDS_LABEL: "false"}
        self.controller.sync()
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.api.vmis = []
        self.controller.sync()
        self.assertEqual(self.drivers(), ("nvidia", "snd_hda_intel"))
        self.assertEqual(self.api.labels, {handoff.OPERANDS_LABEL: "false"})

    def test_keeps_the_host_driver_across_a_failed_bind(self):
        write = self.host.write

        def fail_probe(path, value):
            if path.endswith("drivers_probe"):
                raise OSError("probe failed")
            write(path, value)

        self.api.vmis = [vmi()]
        self.host.write = fail_probe
        self.controller.sync()
        self.host.write = write
        self.controller.sync()
        self.host.broken = {GPU}
        self.api.vmis = []
        self.controller.sync()
        self.assertEqual(self.api.events, ["DeviceReturnFailed"])

    def test_ignores_a_vmi_on_another_node(self):
        self.api.vmis = [vmi(node="node-2")]
        self.assertFalse(self.controller.sync())
        self.assertEqual(self.host.writes, [])
        self.assertEqual(self.api.evicted, [])


class ToHostTest(Case):
    def setUp(self):
        super().setUp()
        self.api.vmis = [vmi()]
        self.controller.sync()
        self.api.vmis = []

    def test_waits_for_the_launcher_pod(self):
        self.api.pods = [pod("launcher", "nvidia.com/RTX_A2000", launcher=True)]
        self.assertTrue(self.controller.sync())
        self.assertEqual(self.drivers(), ("vfio-pci", "vfio-pci"))
        self.assertEqual(self.api.labels, DISABLED)

    def test_waits_while_a_process_holds_the_device(self):
        self.host.held = ["qemu-kvm(10)"]
        self.host.writes = []
        self.assertTrue(self.controller.sync())
        self.now = 301
        self.assertTrue(self.controller.sync())
        self.assertEqual(self.host.writes, [])
        self.assertEqual(self.api.labels, DISABLED)
        self.host.held = []
        self.controller.sync()
        self.assertEqual(self.drivers(), ("nvidia", "snd_hda_intel"))

    def test_returns_the_group_and_removes_the_label(self):
        self.host.persisted = []
        self.assertFalse(self.controller.sync())
        self.assertEqual(self.drivers(), ("nvidia", "snd_hda_intel"))
        self.assertEqual(self.host.persisted, [(GPU, True)])
        self.assertEqual(self.api.labels, {})

    def test_stays_on_vfio_when_the_bind_back_fails(self):
        self.host.broken = {GPU}
        self.controller.sync()
        self.controller.sync()
        self.assertEqual(self.host.driver(GPU), "vfio-pci")
        self.assertEqual(self.api.events, ["DeviceReturnFailed"])
        self.assertEqual(self.api.labels, DISABLED)


if __name__ == "__main__":
    unittest.main()
