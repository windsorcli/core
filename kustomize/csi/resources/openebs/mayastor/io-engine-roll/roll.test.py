#!/usr/bin/env python3
"""Run roll.sh against a fake kubectl, with simulated time."""
import http.server
import json
import os
import pathlib
import subprocess
import tempfile
import threading
import unittest

API = "/api/v1/namespaces/system-csi/services/openebs-api-rest:8081/proxy/v0/"
SELECTOR = "app=io-engine"
ALLOW = "windsorcli.dev/io-engine-restart"
ANA = "openebs.io/csi-node.nvme-ana"
SHIMS = {
    "kubectl": "printf '%s\\n' \"$@\" | curl -sf --data-binary @- $FAKE_URL/kubectl",
    "sleep": "curl -sf --data-binary $1 $FAKE_URL/sleep || kill -TERM $PPID",
    "date": "case $* in *%s*) curl -sf --data-binary x $FAKE_URL/clock ;; *) exec /bin/date \"$@\" ;; esac",
    "timeout": "shift; exec \"$@\"",
}


def pod(node, revision, ready):
    return {
        "metadata": {"name": f"io-{node}-{revision}", "labels": {"controller-revision-hash": revision}},
        "spec": {"nodeName": node},
        "status": {"conditions": [{"type": "Ready", "status": "True" if ready else "False"}]},
    }


def volume(name, replicas, target=None, frontend=None):
    spec = {"uuid": name, "num_replicas": len(replicas)}
    state = {"status": "Online", "replica_topology": {
        f"{name}-{node}": {"node": node, "state": "Online", "child-status": "Online"} for node in replicas}}
    if target:
        spec["target"] = {"node": target, "frontend_nodes": [{"name": frontend or target}]}
        state["target"] = {"node": target}
    return {"spec": spec, "state": state}


def daemonset(count, ready=None, updated=None):
    return {
        "metadata": {"uid": "ds", "generation": 1},
        "spec": {"selector": {"matchLabels": dict([SELECTOR.split("=")])}},
        "status": {"observedGeneration": 1, "desiredNumberScheduled": count,
                   "numberReady": count if ready is None else ready,
                   "updatedNumberScheduled": count if updated is None else updated},
    }


def degrade(state, name, node):
    vol = next(v for v in state["volumes"] if v["spec"]["uuid"] == name)
    vol["state"]["status"] = "Degraded"
    vol["state"]["replica_topology"][f"{name}-{node}"]["child-status"] = "Degraded"


def apply_event(state, event):
    """Apply one scripted change to the cluster."""
    kind, *args = event
    if kind == "degrade":
        degrade(state, *args)
    elif kind == "heal":
        for vol in state["volumes"]:
            vol["state"]["status"] = "Online"
            for replica in vol["state"]["replica_topology"].values():
                replica["child-status"] = "Online"
    elif kind == "ha":
        state["ha"] = daemonset(*args)
    elif kind == "fail":
        state["fail"] = {"path": args[0], "times": args[1]}


def storage_node(state, name):
    node = state["nodes"][name]
    labels = node["cordon"]
    drains = [label for label in labels if label.endswith("-drain")]
    cordons = [label for label in labels if label not in drains]
    key = "drainedstate" if drains else "cordonedstate"
    spec = {"cordondrainstate": {key: {"cordonlabels": cordons, "drainlabels": drains}}} if labels else {}
    return {"id": name, "spec": spec, "state": {"status": node["status"]}}


def rest_get(state, path):
    path = path.removeprefix(API)
    if state["fail"]["times"] and path.split("?")[0] == state["fail"]["path"]:
        state["fail"]["times"] -= 1
        raise ConnectionError(path)
    if path.startswith("volumes"):
        return {"entries": state["volumes"]}
    if path == "nodes":
        return [storage_node(state, name) for name in state["nodes"]]
    return storage_node(state, path.split("/")[1])


def drain(state, node):
    """Move each target off a node, then apply the events scripted for the drain."""
    others = [n for n, v in state["nodes"].items() if n != node and v["status"] == "Online"]
    for vol in state["volumes"]:
        if vol["spec"]["num_replicas"] > 1 and vol["spec"].get("target", {}).get("node") == node:
            vol["spec"]["target"]["node"] = vol["state"]["target"]["node"] = others[0]
    for event in state["on_drain"]:
        apply_event(state, event)
    state["on_drain"] = []


def get(state, args):
    if args[1] == "--raw":
        return rest_get(state, args[2])
    kind = args[1]
    option = {args[i]: args[i + 1] for i in range(len(args) - 1) if args[i].startswith("-")}
    if kind == "daemonset":
        return state["ha"] if args[2] == "openebs-agent-ha-node" else state["ds"]
    if kind == "controllerrevisions":
        return {"items": [{"revision": n, "metadata": {
            "labels": {"controller-revision-hash": h}, "ownerReferences": [{"uid": "ds"}]}}
            for n, h in enumerate(("old", "new"))]}
    if kind == "nodes":
        items = [{"metadata": {"name": n, "labels": state["labels"].get(n, {})}} for n in state["nodes"]]
        if "-l" in option:
            key, value = option["-l"].split("=")
            items = [i for i in items if i["metadata"]["labels"].get(key) == value]
        return {"items": items}
    if option["-l"] != SELECTOR:
        return {"items": [pod("control", "x", True)]}
    items = state["pods"]
    if "--field-selector" in option:
        items = [p for p in items if p["spec"]["nodeName"] == option["--field-selector"].split("=")[1]]
    return {"items": items}


def kubectl(state, args):
    if args[0] == "-n":
        args = args[2:]
    verb = args[0]
    if verb == "get":
        result = get(state, args)
        if result is None:
            return ""
        return f"{args[1]}/{args[2]}" if args[-2:] == ["-o", "name"] else json.dumps(result)
    if args[1] == "--raw":
        _, node, action, label = args[2].removeprefix(API).split("/")
        labels = state["nodes"][node]["cordon"]
        if verb == "delete":
            labels.remove(label)
            return ""
        labels.append(label)
        state["calls"].append([action, node])
        if action == "drain":
            drain(state, node)
        return ""
    old = next(p for p in state["pods"] if p["metadata"]["name"] == args[2])
    node = old["spec"]["nodeName"]
    state["calls"].append(["delete", node])
    state["pods"] = [p for p in state["pods"] if p is not old] + [pod(node, "new", state["starts"])]
    state["nodes"][node]["status"] = "Online"
    return ""


def sleep(state, seconds):
    """Move the clock, apply the events scripted for this sleep, and fail at the Job deadline."""
    state["clock"] += seconds * state["pace"]
    state["calls"].append(["sleep", seconds])
    for event in state["at"].pop(state["sleeps"], []):
        apply_event(state, event)
    state["sleeps"] += 1
    if state["clock"] > state["deadline"]:
        raise TimeoutError
    return ""


def serve(state):
    """Start the server that the kubectl and sleep commands call."""
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            args = self.rfile.read(int(self.headers["Content-Length"])).decode().split("\n")
            try:
                if self.path == "/clock":
                    output = str(state["clock"])
                elif self.path == "/sleep":
                    output = sleep(state, int(args[0]))
                else:
                    output = kubectl(state, args[:-1])
                self.send_response(200)
            except (ConnectionError, TimeoutError):
                output = ""
                self.send_response(503)
            self.end_headers()
            self.wfile.write(output.encode())

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
    return server


class Case(unittest.TestCase):
    def setUp(self):
        self.state = {
            "nodes": {n: {"status": "Online", "cordon": []} for n in ("a", "b", "c")},
            "pods": [pod(n, "old", True) for n in ("a", "b", "c")],
            "volumes": [], "labels": {}, "ds": daemonset(3), "ha": daemonset(3),
            "on_drain": [], "at": {}, "fail": {"path": "", "times": 0}, "calls": [], "clock": 0, "sleeps": 0, "deadline": 360,
            "pace": 1, "starts": True,
        }

    def roll(self):
        """Run the script and return its exit code."""
        server = serve(self.state)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        with tempfile.TemporaryDirectory() as directory:
            for name, body in SHIMS.items():
                shim = pathlib.Path(directory, name)
                shim.write_text(f"#!/bin/sh\n{body}\n")
                shim.chmod(0o755)
            script = os.environ.get("ROLL_SCRIPT", pathlib.Path(__file__).with_name("roll.sh"))
            result = subprocess.run(
                ["sh", str(script)], capture_output=True, text=True, timeout=120,
                env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}",
                     "FAKE_URL": f"http://127.0.0.1:{server.server_port}"})
        self.log = result.stdout + result.stderr
        self.assertEqual([], [n for n, v in self.state["nodes"].items() if v["cordon"]], "left a cordon")
        return result.returncode

    def calls(self, action):
        return [value for kind, value in self.state["calls"] if kind == action]

    def assert_waits(self):
        """The script waits until the Job deadline stops it."""
        self.state["deadline"] = 120
        self.assertEqual(143, self.roll(), self.log)

    def assert_settled(self):
        """Every delete is followed by the settle pause before the next one."""
        since = 60
        for kind, value in self.state["calls"]:
            if kind == "delete":
                self.assertGreaterEqual(since, 60, f"no pause before {value}")
                since = 0
            elif kind == "sleep" and value == 60:
                since = 60


class Healthy(Case):
    def test_replicated_volumes_roll_every_node(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["a", "b", "c"], self.calls("delete"))
        self.assertEqual(["a", "b", "c"], self.calls("drain"))
        self.assert_settled()

    def test_waits_for_an_unhealthy_volume(self):
        self.state["volumes"] = [volume("v", "abc")]
        degrade(self.state, "v", "b")
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))
        self.assertIn("waiting for volumes to be healthy: v", self.log)


class SoleReplica(Case):
    def test_skips_the_node_and_ends(self):
        self.state["volumes"] = [volume("solo", "b", target="b")]
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["a", "c"], self.calls("delete"))
        self.assertEqual(1, self.log.count("skipping b: its restart takes volumes offline: solo."))
        self.assertIn(f"kubectl label node b {ALLOW}=allow", self.log)

    def test_restarts_a_node_with_the_label(self):
        self.state["volumes"] = [volume("solo", "b", target="b")]
        self.state["labels"] = {"b": {ALLOW: "allow"}}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["a", "b", "c"], self.calls("delete"))

    def test_label_covers_one_node(self):
        self.state["volumes"] = [volume("one", "a"), volume("two", "b")]
        self.state["labels"] = {"b": {ALLOW: "allow"}}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["b", "c"], self.calls("delete"))

    def test_label_does_not_cover_an_unhealthy_volume(self):
        self.state["volumes"] = [volume("v", "abc")]
        self.state["labels"] = {n: {ALLOW: "allow"} for n in "abc"}
        degrade(self.state, "v", "b")
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_waits_for_an_unhealthy_volume_on_another_node(self):
        self.state["volumes"] = [volume("solo", "a"), volume("v", "bc")]
        degrade(self.state, "v", "b")
        self.state["at"] = {2: [["heal"]]}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["b", "c"], self.calls("delete"))


class Drain(Case):
    def test_volume_that_degrades_during_the_drain_keeps_the_pod(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["on_drain"] = [["degrade", "v", "b"]]
        self.assert_waits()
        self.assertEqual(["a"], self.calls("drain"))
        self.assertEqual([], self.calls("delete"))

    def test_roll_continues_when_the_volume_heals(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["on_drain"] = [["degrade", "v", "b"]]
        self.state["at"] = {3: [["heal"]]}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["a", "b", "c"], self.calls("delete"))

    def test_ha_agent_that_fails_during_the_drain_keeps_the_pod(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["on_drain"] = [["ha", 3, 2]]
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_read_that_fails_after_the_drain_keeps_the_pod(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["on_drain"] = [["fail", "volumes", 1000]]
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_volume_that_degrades_while_another_read_retries_keeps_the_pod(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["on_drain"] = [["fail", "nodes", 3]]
        self.state["at"] = {1: [["degrade", "v", "b"]]}
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_waits_for_every_ha_agent(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["ha"] = daemonset(3, ready=2)
        self.assert_waits()
        self.assertEqual([], self.calls("cordon") + self.calls("drain") + self.calls("delete"))
        self.assertIn("waiting for every openebs-agent-ha-node pod to be Ready", self.log)

    def test_waits_for_an_ha_agent_rollout(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["ha"] = daemonset(3, updated=1)
        self.state["at"] = {1: [["ha", 3]]}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["sleep", 30], self.state["calls"][0])
        self.assertEqual(["a", "b", "c"], self.calls("delete"))

    def test_skips_a_target_that_cannot_move(self):
        cases = {"no HA agent": {"ha": None}, "no NVMe ANA": {"labels": {"c": {ANA: "false"}}}}
        for name, change in cases.items():
            with self.subTest(name):
                self.setUp()
                self.state.update(change)
                self.state["volumes"] = [volume("v", "abc", target="a", frontend="c")]
                self.assertEqual(0, self.roll(), self.log)
                self.assertEqual(["b", "c"], self.calls("delete"))
                self.assertIn("skipping a: its restart takes volumes offline: v.", self.log)

    def test_skips_the_target_of_a_one_replica_volume(self):
        self.state["volumes"] = [volume("solo", "b", target="a")]
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["c"], self.calls("delete"))
        self.assertIn("skipping a: its restart takes volumes offline: solo.", self.log)

    def test_label_restarts_a_node_whose_target_cannot_move(self):
        self.state["ha"] = None
        self.state["volumes"] = [volume("v", "abc", target="a")]
        self.state["labels"] = {"a": {ALLOW: "allow"}}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["a", "b", "c"], self.calls("delete"))
        self.assertNotIn("a", self.calls("drain"))


class NotReady(Case):
    def setUp(self):
        super().setUp()
        self.state["pods"][1] = pod("b", "old", False)

    def test_checks_volumes_when_the_storage_node_is_online(self):
        self.state["volumes"] = [volume("v", "abc", target="b")]
        degrade(self.state, "v", "c")
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_restarts_when_its_own_replica_is_faulted(self):
        self.state["volumes"] = [volume("v", "abc", target="a")]
        degrade(self.state, "v", "b")
        self.state["at"] = {0: [["heal"]]}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["b", "a", "c"], self.calls("delete"))
        self.assertNotIn(30, self.calls("sleep"), "waited for the volume before the restart")
        self.assert_settled()

    def test_waits_for_an_unhealthy_volume_that_it_serves(self):
        self.state["volumes"] = [volume("v", "abc", target="b")]
        degrade(self.state, "v", "b")
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))

    def test_keeps_the_sole_replica_when_the_storage_node_is_online(self):
        self.state["volumes"] = [volume("solo", "b")]
        self.assert_waits()
        self.assertEqual([], self.calls("delete"))
        self.assertIn("skipping b", self.log)

    def test_goes_first_and_drains_when_the_storage_node_is_online(self):
        self.state["volumes"] = [volume("v", "abc", target="b")]
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["b", "a", "c"], self.calls("delete"))
        self.assertEqual("b", self.calls("drain")[0])
        self.assert_settled()

    def test_restarts_at_once_when_the_storage_node_is_offline(self):
        self.state["nodes"]["b"]["status"] = "Offline"
        self.state["volumes"] = [volume("solo", "b"), volume("v", "abc")]
        degrade(self.state, "v", "b")
        self.state["at"] = {0: [["heal"]]}
        self.assertEqual(0, self.roll(), self.log)
        self.assertEqual(["b", "a", "c"], self.calls("delete"))
        self.assertNotIn("b", self.calls("cordon"))
        self.assert_settled()


class RunLimit(Case):
    """Each sleep counts tenfold, so that a run reaches the 3600-second Job deadline quickly."""

    def setUp(self):
        super().setUp()
        self.state.update(pace=10, deadline=3600)

    def test_stops_before_the_deadline_with_the_reason(self):
        self.state["volumes"] = [volume("v", "abc")]
        degrade(self.state, "v", "b")
        self.assertEqual(1, self.roll(), self.log)
        self.assertIn("Last state: waiting for volumes to be healthy: v", self.log.splitlines()[-1])

    def test_releases_the_node_of_a_pod_that_does_not_start(self):
        self.state["starts"] = False
        self.assertEqual(1, self.roll(), self.log)
        self.assertEqual(["a"], self.calls("delete"))
        self.assertIn("Last state: waiting for a Ready openebs-io-engine pod of revision new on a", self.log)


if __name__ == "__main__":
    unittest.main()
