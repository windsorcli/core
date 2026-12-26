import base64
import copy
import hashlib
import importlib.util
import os
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location(
    "driver", os.path.join(os.path.dirname(os.path.abspath(__file__)), "driver.py")
)
driver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(driver)

SHARED = ["homeassistant"]


def claim(namespace, name, created="2026-01-01T00:00:00Z", **spec):
    return {
        "metadata": {
            "namespace": namespace,
            "name": name,
            "uid": "uid-%s-%s" % (namespace, name),
            "generation": 1,
            "creationTimestamp": created,
        },
        "spec": spec,
    }


CLAIMS = [
    claim(
        "tuya",
        "bridge",
        topicRoots=["tuya2mqtt"],
        subscribe=["tuya2mqtt/+/+/set"],
        publish=["tuya2mqtt/#", "homeassistant/#"],
        exports={
            "subscribe": ["tuya2mqtt/#"],
            "publish": ["tuya2mqtt/+/+/set"],
            "borrowers": [{"namespace": "auto", "subscribe": ["tuya2mqtt/#"], "publish": ["tuya2mqtt/+/+/set"]}],
        },
    ),
    claim(
        "lutron",
        "bridge",
        topicRoots=["lutron2mqtt"],
        subscribe=["lutron2mqtt/+/set"],
        publish=["lutron2mqtt/#"],
        exports={"subscribe": ["lutron2mqtt/#"], "publish": ["lutron2mqtt/+/set"]},
    ),
    claim("home", "assistant", subscribe=["homeassistant/#"], consumer=True),
    claim("auto", "mations", topicRoots=["automations"], subscribe=["automations/#"], publish=["automations/#"]),
]
NAMESPACES = {"tuya", "lutron", "home", "auto"}


def resolve(claims, namespaces=NAMESPACES):
    if not isinstance(namespaces, dict):
        namespaces = dict.fromkeys(namespaces, "2026-01-01T00:00:00Z")
    return driver.resolve(claims, namespaces, SHARED)


def grant(namespace="auto", **filters):
    return {"borrowers": [dict(filters, namespace=namespace)]}


class ResolveTest(unittest.TestCase):
    def test_rejects_a_long_username(self):
        _, results, _ = resolve([claim("auto", "x" * 60)])
        self.assertEqual(results[("auto", "x" * 60)][0], "InvalidName")

    def test_breaks_a_namespace_age_tie_by_name(self):
        _, results, _ = resolve([claim("a", "x"), claim("a-b", "x")], {"a", "a-b"})
        self.assertEqual(results[("a", "x")][0], "Applied")
        self.assertEqual(results[("a-b", "x")][0], "NamespaceNested")

    def test_names_the_oldest_namespace_of_a_nested_chain(self):
        namespaces = {"a": "2026-01-01T00:00:00Z", "a-b": "2026-02-01T00:00:00Z", "a-b-c": "2026-03-01T00:00:00Z"}
        _, results, _ = resolve([claim(n, "x") for n in namespaces], namespaces)
        self.assertEqual(results[("a", "x")][0], "Applied")
        self.assertIn("older namespace a", results[("a-b", "x")][1])
        self.assertIn("older namespace a", results[("a-b-c", "x")][1])

    def test_does_not_nest_a_name_without_a_dash_boundary(self):
        users, _, _ = resolve([claim("auto", "x"), claim("automations", "x")], {"auto", "automations"})
        self.assertEqual(len(users), 2)

    def test_keeps_the_acls_of_other_users_when_a_pair_is_nested(self):
        before, _, _ = resolve(CLAIMS)
        nested = {n: "2026-01-01T00:00:00Z" for n in NAMESPACES} | {"auto-x": "2026-06-01T00:00:00Z"}
        after, results, _ = resolve(CLAIMS + [claim("auto-x", "y")], nested)
        self.assertEqual(results[("auto-x", "y")][0], "NamespaceNested")
        self.assertEqual(driver.render_acl(after), driver.render_acl(before))

    def test_reserves_a_root_for_the_namespace_of_the_same_name(self):
        thief = claim("home", "thief", created="2025-01-01T00:00:00Z", topicRoots=["auto"])
        users, results, _ = resolve(CLAIMS + [thief])
        self.assertEqual(results[("home", "thief")], ("RootReserved", "root auto is reserved by namespace auto"))
        self.assertNotIn("home-thief", [u["username"] for u in users])

    def test_reserves_a_root_that_starts_with_the_namespace_and_a_dash(self):
        thief = claim("home", "thief", topicRoots=["auto-pico"])
        owner = claim("auto", "pico", created="2026-03-01T00:00:00Z", topicRoots=["auto-pico"])
        _, results, _ = resolve(CLAIMS + [thief, owner])
        self.assertEqual(results[("home", "thief")][0], "RootReserved")
        self.assertEqual(results[("auto", "pico")][0], "Applied")

    def test_does_not_reserve_a_root_for_an_unlabeled_namespace(self):
        users, _, _ = resolve([claim("home", "x", topicRoots=["unlabeled"])])
        self.assertEqual(len(users), 1)

    def test_keeps_a_root_while_its_owner_is_invalid(self):
        broken = copy.deepcopy(CLAIMS[0])
        broken["spec"]["publish"] = ["#"]
        thief = claim("auto", "thief", created="2026-03-01T00:00:00Z", topicRoots=["tuya2mqtt"])
        _, results, _ = resolve([broken, thief])
        self.assertEqual(results[("tuya", "bridge")][0], "InvalidFilter")
        self.assertEqual(results[("auto", "thief")][0], "RootTaken")

    def test_rejects_a_shared_root(self):
        _, results, _ = resolve([claim("auto", "ha", topicRoots=["homeassistant"])])
        self.assertEqual(results[("auto", "ha")], ("InvalidRoot", "root homeassistant is shared"))

    def test_rejects_a_filter_outside_the_usable_roots(self):
        for topic, reason in (("lutron2mqtt/#", "FilterNotExported"), ("+/state", "FilterNotExported"), ("#", "InvalidFilter")):
            _, results, _ = resolve([claim("auto", "x", topicRoots=["automations"], subscribe=[topic])])
            self.assertEqual(results[("auto", "x")][0], reason, topic)

    def test_rejects_an_export_under_a_shared_root(self):
        _, results, _ = resolve(
            [claim("auto", "x", topicRoots=["automations"], exports={"subscribe": ["homeassistant/#"]})]
        )
        self.assertEqual(results[("auto", "x")][0], "InvalidFilter")


class CoversTest(unittest.TestCase):
    def test_compares_level_by_level(self):
        for export, covered, uncovered in (
            (
                "a/+/set",
                ("a/b/set", "a/+/set", "a//set"),
                ("a/b", "a/#", "a/b/#", "a/b/set/x", "a/b/set/#", "a/b/Set", "a/b/+"),
            ),
            ("a/#", ("a", "a/#", "a/+", "a/b/c", "a/+/#"), ("b", "+/b")),
            ("a/b", ("a/b",), ("a/+", "a", "a/b/c", "a/b/#")),
            ("a/+/#", ("a/b", "a/+", "a/b/c/#"), ("a", "a/#")),
        ):
            for topic in covered:
                self.assertTrue(driver.covers(export, topic), (export, topic))
            for topic in uncovered:
                self.assertFalse(driver.covers(export, topic), (export, topic))


class BorrowTest(unittest.TestCase):
    def borrower(self, **spec):
        return resolve(CLAIMS + [claim("auto", "x", **spec)])

    def test_accepts_filters_that_an_export_covers(self):
        users, results, _ = self.borrower(subscribe=["tuya2mqtt/porch/state"], publish=["tuya2mqtt/+/light/set"])
        self.assertEqual(results[("auto", "x")], ("Applied", ""))
        self.assertIn(
            "user auto-x\ntopic read tuya2mqtt/porch/state\ntopic write tuya2mqtt/+/light/set\n",
            driver.render_acl(users),
        )

    def test_requires_an_export_in_the_same_direction(self):
        _, results, _ = self.borrower(publish=["tuya2mqtt/porch/state"])
        self.assertEqual(results[("auto", "x")][0], "FilterNotExported")

    def test_does_not_combine_exports(self):
        owner = claim("auto", "o", topicRoots=["o"], exports=grant(subscribe=["o/a", "o/b"]))
        _, results, _ = resolve([owner, claim("auto", "x", subscribe=["o/+"])])
        self.assertEqual(results[("auto", "x")][0], "FilterNotExported")

    def test_rejects_a_borrow_by_a_consumer(self):
        _, results, _ = self.borrower(consumer=True, subscribe=["tuya2mqtt/porch/state"])
        self.assertEqual(results[("auto", "x")][0], "InvalidFilter")

    def test_reports_a_broken_filter_before_an_uncovered_one(self):
        _, results, _ = self.borrower(subscribe=["tuya2mqtt/porch/state"], publish=["nobody/a", "$SYS/a"])
        self.assertEqual(results[("auto", "x")][0], "InvalidFilter")

    def test_ignores_the_exports_of_a_user_that_is_not_applied(self):
        claims = copy.deepcopy(CLAIMS)
        claims[0]["spec"]["publish"].append("#")
        _, results, _ = resolve(claims + [claim("auto", "x", subscribe=["tuya2mqtt/porch/state"])])
        self.assertEqual(results[("auto", "x")][0], "FilterNotExported")

    def test_drops_a_chain_of_borrowers(self):
        first = claim("auto", "a", topicRoots=["a"], subscribe=["missing/x"], exports=grant(subscribe=["a/#"]))
        second = claim("auto", "b", topicRoots=["b"], subscribe=["a/x"], exports=grant(subscribe=["b/#"]))
        third = claim("auto", "c", subscribe=["b/x"])
        users, results, _ = resolve([third, second, first])
        self.assertEqual(users, [])
        self.assertEqual({r[0] for r in results.values()}, {"FilterNotExported"})

    def test_accepts_users_that_borrow_from_each_other(self):
        first = claim("auto", "a", topicRoots=["a"], subscribe=["b/x"], exports=grant(subscribe=["a/#"]))
        second = claim("auto", "b", topicRoots=["b"], subscribe=["a/x"], exports=grant(subscribe=["b/#"]))
        users, _, _ = resolve([first, second])
        self.assertEqual(len(users), 2)

    def test_rejects_a_borrow_from_a_namespace_without_an_entry(self):
        users, results, _ = resolve(CLAIMS + [claim("home", "x", subscribe=["tuya2mqtt/porch/state"])])
        self.assertEqual(
            results[("home", "x")],
            ("FilterNotExported", 'subscribe: filter "tuya2mqtt/porch/state" is not covered by an export'),
        )
        self.assertNotIn("home-x", [u["username"] for u in users])

    def test_keeps_an_entry_filter_out_of_the_consumer_grants(self):
        owner = claim("auto", "o", topicRoots=["o"], exports=grant(subscribe=["o/a"]))
        users, results, _ = resolve([owner, claim("auto", "x", subscribe=["o/a"]), CLAIMS[2]])
        self.assertEqual(results[("auto", "x")], ("Applied", ""))
        self.assertEqual(driver.render_acl(users).count("topic read o/a"), 1)

    def test_rejects_a_bad_entry(self):
        for entries, message in (
            (
                [{"namespace": "auto"}, {"namespace": "auto"}],
                "exports.borrowers: namespace auto has more than one entry",
            ),
            (
                [{"namespace": "auto", "publish": ["homeassistant/x"]}],
                "exports.borrowers[0].publish: filter 'homeassistant/x' is outside the user's roots",
            ),
            (
                [{"namespace": "auto", "subscribe": ["o/#/x"]}],
                "exports.borrowers[0].subscribe: filter 'o/#/x' has a # that is not the whole last level",
            ),
        ):
            _, results, _ = resolve([claim("auto", "o", topicRoots=["o"], exports={"borrowers": entries})])
            self.assertEqual(results[("auto", "o")], ("InvalidFilter", message))


class BorrowAllTest(unittest.TestCase):
    def exporter(self, i, namespace="home", **spec):
        root = "routine-%d" % i
        exports = grant(namespace, subscribe=[root + "/state"], publish=[root + "/set"])
        return claim("auto", root, topicRoots=[root], exports=exports, **spec)

    def lines(self, claims, username="home-x"):
        """Returns the results and the ACL lines of one user."""
        users, results, _ = resolve(claims)
        blocks = dict(b.rstrip("\n").split("\n", 1) for b in driver.render_acl(users).split("\n\n") if "\n" in b.rstrip("\n"))
        return results, blocks.get("user " + username, "").splitlines()

    def test_grants_the_entries_of_every_exporter(self):
        results, lines = self.lines([self.exporter(i) for i in range(40)] + [claim("home", "x", borrowAll=True)])
        self.assertEqual(results[("home", "x")], ("Applied", ""))
        self.assertEqual(
            sorted(lines),
            sorted(
                ["topic read routine-%d/state" % i for i in range(40)]
                + ["topic write routine-%d/set" % i for i in range(40)]
            ),
        )

    def test_leaves_out_a_refused_exporter(self):
        claims = [self.exporter(0), self.exporter(1, publish=["#"]), claim("home", "x", borrowAll=True)]
        results, lines = self.lines(claims)
        self.assertEqual(results[("auto", "routine-1")][0], "InvalidFilter")
        self.assertEqual(results[("home", "x")], ("Applied", ""))
        self.assertEqual(lines, ["topic read routine-0/state", "topic write routine-0/set"])

    def test_leaves_out_an_exporter_with_an_uncovered_filter(self):
        claims = [self.exporter(0), self.exporter(1, subscribe=["nobody/a"]), claim("home", "x", borrowAll=True)]
        results, lines = self.lines(claims)
        self.assertEqual(results[("auto", "routine-1")][0], "FilterNotExported")
        self.assertEqual(results[("home", "x")], ("Applied", ""))
        self.assertEqual(lines, ["topic read routine-0/state", "topic write routine-0/set"])

    def test_leaves_out_other_namespaces_and_consumer_exports(self):
        panel = claim("auto", "panel", topicRoots=["panel"], exports={"subscribe": ["panel/#"], "publish": ["panel/set"]})
        claims = [self.exporter(0), self.exporter(1, namespace="lutron"), panel, claim("home", "x", borrowAll=True)]
        _, lines = self.lines(claims)
        self.assertEqual(lines, ["topic read routine-0/state", "topic write routine-0/set"])

    def test_keeps_the_direction_of_a_grant(self):
        for field, line in (("subscribe", "topic read o/a"), ("publish", "topic write o/a")):
            owner = claim("auto", "o", topicRoots=["o"], exports=grant("home", **{field: ["o/a"]}))
            _, lines = self.lines([owner, claim("home", "x", borrowAll=True)])
            self.assertEqual(lines, [line])

    def test_leaves_out_the_entry_of_the_user_itself(self):
        owner = claim("home", "x", topicRoots=["o"], borrowAll=True, exports=grant("home", publish=["o/a"]))
        _, lines = self.lines([owner])
        self.assertEqual(lines, [])

    def test_does_not_pass_on_a_grant(self):
        middle = claim("lutron", "m", topicRoots=["m"], borrowAll=True, exports=grant("home", subscribe=["m/a"]))
        _, lines = self.lines([self.exporter(0, namespace="lutron"), middle, claim("home", "x", borrowAll=True)])
        self.assertEqual(lines, ["topic read m/a"])

    def test_grants_nothing_without_the_field(self):
        for spec in ({}, {"borrowAll": False}):
            results, lines = self.lines([self.exporter(0), claim("home", "x", **spec)])
            self.assertEqual(results[("home", "x")], ("Applied", ""))
            self.assertEqual(lines, [])

    def test_keeps_the_rules_for_listed_filters(self):
        for topic, reason in (("routine-0/state", "Applied"), ("routine-0/other", "FilterNotExported")):
            results, _ = self.lines([self.exporter(0), claim("home", "x", borrowAll=True, subscribe=[topic])])
            self.assertEqual(results[("home", "x")][0], reason, topic)

    def test_rejects_a_consumer(self):
        results, lines = self.lines([self.exporter(0), claim("home", "x", borrowAll=True, consumer=True)])
        self.assertEqual(results[("home", "x")], ("InvalidFilter", "borrowAll: a consumer cannot borrow"))
        self.assertEqual(lines, [])


class ParseSharedRootsTest(unittest.TestCase):
    def test_drops_blank_and_invalid_roots(self):
        with mock.patch.object(driver, "log"):
            self.assertEqual(driver.parse_shared_roots(" homeassistant, ,a/b,zigbee2mqtt "), ["homeassistant", "zigbee2mqtt"])


class FilterErrorTest(unittest.TestCase):
    def test_accepts_well_formed_filters(self):
        for topic in ("a/b", "a/+/c", "a/#", "+/a", "a/b/+", "+/a/#"):
            self.assertIsNone(driver.filter_error(topic), topic)

    def test_rejects_broken_filters(self):
        for topic in ("$SYS/#", "#", "+/#", "+/+/#", "+/+/+/#", "a/#/b", "a/b#", "a+/b", "a/\x00"):
            self.assertIsNotNone(driver.filter_error(topic), topic)


class RenderAclTest(unittest.TestCase):
    def test_writes_exact_lines(self):
        users, _, _ = resolve(CLAIMS)
        self.assertEqual(
            driver.render_acl(users),
            "user auto-mations\n"
            "topic read automations/#\n"
            "topic write automations/#\n"
            "\n"
            "user home-assistant\n"
            "topic read homeassistant/#\n"
            "topic read lutron2mqtt/#\n"
            "topic write lutron2mqtt/+/set\n"
            "topic read tuya2mqtt/#\n"
            "topic write tuya2mqtt/+/+/set\n"
            "\n"
            "user lutron-bridge\n"
            "topic read lutron2mqtt/+/set\n"
            "topic write lutron2mqtt/#\n"
            "\n"
            "user tuya-bridge\n"
            "topic read tuya2mqtt/+/+/set\n"
            "topic write tuya2mqtt/#\n"
            "topic write homeassistant/#\n",
        )

    def test_writes_an_empty_file_without_users(self):
        self.assertEqual(driver.render_acl([]), "")


class RenderPasswdTest(unittest.TestCase):
    def test_lists_password_users_with_a_stored_hash(self):
        users, _, _ = resolve(CLAIMS)
        users[0]["auth"] = "certificate"
        store = {u["username"]: "h-" + u["username"] for u in users[1:3]}
        self.assertEqual(
            driver.render_passwd(store, users),
            "".join("%s:h-%s\n" % (n, n) for n in sorted(store)),
        )


class DesiredStatusTest(unittest.TestCase):
    def test_keeps_the_transition_time_while_ready_holds(self):
        c = claim("auto", "x")
        first = driver.desired_status(c, "auto-x", "Applied", "", "", "t1")
        c["status"] = first
        self.assertIsNone(driver.desired_status(c, "auto-x", "Applied", "", "", "t2"))
        failed = driver.desired_status(c, "auto-x", "InvalidFilter", "bad", "", "t3")
        self.assertEqual(failed["conditions"][0]["lastTransitionTime"], "t3")
        c["status"] = failed
        same = driver.desired_status(c, "auto-x", "RootTaken", "taken", "", "t4")
        self.assertEqual(same["conditions"][0]["lastTransitionTime"], "t3")


class FakeApi:
    """Serves the requests the driver makes from an in-memory object map."""

    def __init__(self, claims, namespaces):
        self.objects = {}
        self.claims = claims
        self.namespaces = namespaces

    def list(self, path, params=None):
        if path == driver.USERS_PATH:
            return self.claims
        return [{"metadata": {"name": n, "creationTimestamp": "2026-01-01T00:00:00Z"}} for n in sorted(self.namespaces)]

    def request(self, method, path, body=None, content_type="application/json"):
        if method == "GET":
            obj = self.objects.get(path)
            return (200, copy.deepcopy(obj)) if obj else (404, None)
        if method == "POST":
            if "namespace" not in body["metadata"]:
                body["metadata"]["namespace"] = path.split("/")[4]
            target = "%s/%s" % (path, body["metadata"]["name"])
            if target in self.objects:
                return 409, None
            self.objects[target] = copy.deepcopy(body)
            return 201, copy.deepcopy(body)
        if method == "PUT":
            self.objects[path] = copy.deepcopy(body)
            return 200, body
        if path.endswith("/status"):
            key = tuple(path.split("/")[5:8:2])
            for c in self.claims:
                if driver.claim_key(c) == key:
                    c["status"] = copy.deepcopy(body["status"])
            return 200, None
        obj = self.objects.get(path)
        if obj is None:
            return 404, None
        for op in body:
            parts = [p.replace("~1", "/") for p in op["path"].split("/")[1:]]
            parent = obj
            for part in parts[:-1]:
                parent = parent.setdefault(part, {})
            if op["op"] == "test" and parent.get(parts[-1]) != op["value"]:
                return 422, None
            if op["op"] == "add":
                parent[parts[-1]] = op["value"]
        return 200, None

    def secret(self, namespace, name):
        return self.objects.get("/api/v1/namespaces/%s/secrets/%s" % (namespace, name))

    def password(self, namespace, name):
        return base64.b64decode(self.secret(namespace, name)["data"]["password"]).decode()


class SyncTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.api = FakeApi(copy.deepcopy(CLAIMS[:2]), {"tuya", "lutron"})
        self.driver = driver.Driver(self.api, "system-mqtt", self.tmp.name, self.tmp.name, SHARED)
        patcher = mock.patch.object(driver, "reload_broker")
        self.reload = patcher.start()
        self.addCleanup(patcher.stop)

    def passwd(self):
        with open(os.path.join(self.tmp.name, "passwd")) as f:
            return dict(line.split(":", 1) for line in f.read().splitlines())

    def assert_password_matches(self, username, password):
        _, _, iterations, salt, digest = self.passwd()[username].split("$")
        expected = hashlib.pbkdf2_hmac("sha512", password.encode(), base64.b64decode(salt), int(iterations))
        self.assertEqual(base64.b64decode(digest), expected)

    def test_keeps_the_password_across_syncs(self):
        self.driver.sync()
        before = self.api.password("tuya", "mqtt-user-bridge")
        self.driver.sync()
        self.assertEqual(self.api.password("tuya", "mqtt-user-bridge"), before)
        self.reload.assert_called_once()

    def add_borrower(self, **spec):
        self.api.namespaces = self.api.namespaces | {"auto"}
        self.api.claims.append(claim("auto", "x", subscribe=["tuya2mqtt/porch/state"], **spec))

    def reason(self, index):
        return self.api.claims[index]["status"]["conditions"][0]["reason"]

    def acl(self):
        with open(os.path.join(self.tmp.name, "acl")) as f:
            return f.read()

    def test_follows_an_export_that_is_removed_and_restored(self):
        self.add_borrower()
        self.driver.sync()
        self.assertEqual(self.reason(2), "Applied")
        password = self.api.password("auto", "mqtt-user-x")
        exports = self.api.claims[0]["spec"].pop("exports")
        self.driver.sync()
        self.assertEqual(self.reason(2), "FilterNotExported")
        self.assertNotIn("auto-x", self.passwd())
        self.assertNotIn("user auto-x", self.acl())
        self.api.claims[0]["spec"]["exports"] = exports
        self.driver.sync()
        self.assertEqual(self.reason(2), "Applied")
        self.assert_password_matches("auto-x", password)

    def test_drops_a_borrower_of_a_user_with_a_foreign_secret(self):
        self.add_borrower(auth="certificate")
        self.api.objects["/api/v1/namespaces/tuya/secrets/mqtt-user-bridge"] = {"metadata": {"labels": {}}}
        self.driver.sync()
        self.driver.sync()
        self.assertEqual(self.reason(2), "FilterNotExported")
        self.assertNotIn("user auto-x", self.acl())

    def test_updates_a_borrow_all_user_when_an_exporter_comes_and_goes(self):
        self.api.namespaces = self.api.namespaces | {"auto"}
        exporter = self.api.claims.pop(0)
        self.api.claims.append(claim("auto", "x", borrowAll=True))
        self.driver.sync()
        self.assertEqual(self.reason(1), "Applied")
        self.assertNotIn("tuya2mqtt", self.acl())
        password = self.api.password("auto", "mqtt-user-x")
        self.api.claims.append(exporter)
        self.driver.sync()
        self.assertIn("user auto-x\ntopic read tuya2mqtt/#\ntopic write tuya2mqtt/+/+/set\n", self.acl())
        self.api.claims.pop()
        self.driver.sync()
        self.assertEqual(self.reason(1), "Applied")
        self.assertNotIn("tuya2mqtt", self.acl())
        self.assert_password_matches("auto-x", password)

    def test_leaves_out_an_exporter_with_a_foreign_secret(self):
        self.api.namespaces = self.api.namespaces | {"auto"}
        self.api.claims.append(claim("auto", "x", borrowAll=True))
        self.api.objects["/api/v1/namespaces/tuya/secrets/mqtt-user-bridge"] = {"metadata": {"labels": {}}}
        self.driver.sync()
        self.driver.sync()
        self.assertEqual(self.reason(0), "SecretConflict")
        self.assertEqual(self.reason(2), "Applied")
        self.assertNotIn("tuya2mqtt", self.acl())

    def test_waits_for_the_issued_certificate(self):
        self.api.claims[0]["spec"]["auth"] = "certificate"
        self.driver.sync()
        cert = self.api.objects["/apis/cert-manager.io/v1/namespaces/tuya/certificates/mqtt-user-bridge"]
        self.assertEqual(cert["spec"]["commonName"], "tuya-bridge")
        self.assertEqual(self.api.claims[0]["status"]["conditions"][0]["reason"], "CertificatePending")
        self.assertNotIn("tuya-bridge", self.passwd())
        self.api.objects["/api/v1/namespaces/tuya/secrets/mqtt-user-bridge"] = {
            "metadata": {"labels": {driver.USER_LABEL: "tuya-bridge"}},
            "data": {"tls.crt": "x"},
        }
        self.driver.sync()
        data = self.api.secret("tuya", "mqtt-user-bridge")["data"]
        self.assertEqual(base64.b64decode(data["port"]).decode(), "8884")
        self.assertEqual(self.api.claims[0]["status"]["conditions"][0]["reason"], "Applied")

    def test_reloads_on_a_new_server_certificate(self):
        path = os.path.join(self.tmp.name, "tls.crt")
        with open(path, "w") as f:
            f.write("one")
        self.driver.sync()
        self.driver.sync()
        self.assertEqual(self.reload.call_count, 1)
        with open(path, "w") as f:
            f.write("two")
        self.driver.sync()
        self.assertEqual(self.reload.call_count, 2)


if __name__ == "__main__":
    unittest.main()
