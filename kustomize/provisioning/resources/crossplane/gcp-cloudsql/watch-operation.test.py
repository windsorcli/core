"""Unit tests for gcp-cloudsql/watch-operation.yaml's embedded script.

Run with task test:composition-functions. request/response are faked well enough
to exercise operate()'s branching, not just the pure builder functions.
"""

import base64
import collections
import pathlib
import subprocess
import sys
import types
import unittest


class _DesiredResource:
    def __init__(self):
        self.resource = {}
        self.ready = False


class _FakeResponse:
    def __init__(self):
        self.desired = types.SimpleNamespace(
            resources=collections.defaultdict(_DesiredResource)
        )
        self.output = None
        self.requirements = []


def _stub_crossplane_sdk():
    crossplane_mod = types.ModuleType("crossplane")
    function_mod = types.ModuleType("crossplane.function")

    function_mod.request = types.SimpleNamespace(
        get_required_resource=lambda req, name: req.get(name)
    )

    def require_resources(rsp, **kwargs):
        rsp.requirements.append(kwargs)

    def set_output(rsp, output):
        rsp.output = output

    function_mod.response = types.SimpleNamespace(
        require_resources=require_resources, set_output=set_output
    )
    proto_mod = types.ModuleType("crossplane.function.proto")
    proto_v1_mod = types.ModuleType("crossplane.function.proto.v1")
    run_function_pb2_mod = types.SimpleNamespace(
        RunFunctionRequest=object,
        RunFunctionResponse=object,
    )

    crossplane_mod.function = function_mod
    function_mod.proto = proto_mod
    proto_mod.v1 = proto_v1_mod
    proto_v1_mod.run_function_pb2 = run_function_pb2_mod

    sys.modules["crossplane"] = crossplane_mod
    sys.modules["crossplane.function"] = function_mod
    sys.modules["crossplane.function.proto"] = proto_mod
    sys.modules["crossplane.function.proto.v1"] = proto_v1_mod
    sys.modules["crossplane.function.proto.v1.run_function_pb2"] = (
        run_function_pb2_mod
    )


_stub_crossplane_sdk()

_source = pathlib.Path(__file__).with_name("watch-operation.yaml")
_script = subprocess.check_output(
    ["yq", "-r", ".spec.operationTemplate.spec.pipeline[0].input.script", str(_source)], text=True
)
watch_operation = types.ModuleType("watch_operation")
exec(compile(_script, str(_source), "exec"), watch_operation.__dict__)


def _b64(value):
    return base64.b64encode(value.encode()).decode()


def _server(name="demo-db", uid="abc-123", endpoint="10.0.0.5"):
    return {
        "apiVersion": "sql.gcp.upbound.io/v1beta2",
        "kind": "DatabaseInstance",
        "metadata": {"name": name, "uid": uid},
        "status": {"atProvider": {"privateIpAddress": endpoint}},
    }


class NameHelperTests(unittest.TestCase):
    def test_admin_secret_name_derives_from_server_name(self):
        self.assertEqual(
            watch_operation.admin_secret_name("demo-db"), "demo-db-admin-credentials"
        )

    def test_admin_user_name_derives_from_server_name(self):
        self.assertEqual(watch_operation.admin_user_name("demo-db"), "demo-db-admin")

    def test_connection_secret_name_derives_from_server_name(self):
        self.assertEqual(
            watch_operation.connection_secret_name("demo-db"), "demo-db-connection"
        )


class BuildAdminSecretTests(unittest.TestCase):
    def test_username_matches_admin_user_name(self):
        secret = watch_operation.build_admin_secret("demo-db", [])
        self.assertEqual(secret["stringData"]["username"], "demo-db-admin")

    def test_lands_in_the_admin_namespace(self):
        secret = watch_operation.build_admin_secret("demo-db", [])
        self.assertEqual(secret["metadata"]["namespace"], "system-database")


class BuildAdminUserTests(unittest.TestCase):
    def test_references_its_own_generated_secret(self):
        user = watch_operation.build_admin_user("demo-db", "demo-db-admin", [])
        self.assertEqual(
            user["spec"]["forProvider"]["passwordSecretRef"],
            {"name": "demo-db-admin-credentials", "namespace": "system-database", "key": "password"},
        )


class OperateCreatesOwnAdminIdentityTests(unittest.TestCase):
    def test_creates_secret_and_user_in_one_run(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(endpoint=""),
            "admin-user": None,
            "admin-secret": None,
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        secret = rsp.desired.resources["admin-secret"].resource
        user = rsp.desired.resources["admin-user"].resource
        self.assertEqual(secret["metadata"]["name"], "demo-db-admin-credentials")
        self.assertEqual(
            user["spec"]["forProvider"]["passwordSecretRef"]["name"],
            "demo-db-admin-credentials",
        )
        self.assertIn("waiting", rsp.output)

    def test_completes_the_whole_chain_in_one_run_once_the_endpoint_is_known(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": None,
            "admin-secret": None,
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        secret = rsp.desired.resources["admin-secret"].resource
        conn = rsp.desired.resources["connection-secret"].resource
        self.assertIn("admin-user", rsp.desired.resources)
        self.assertEqual(conn["stringData"]["password"], secret["stringData"]["password"])
        self.assertEqual(conn["stringData"]["username"], "demo-db-admin")
        self.assertEqual(conn["stringData"]["endpoint"], "10.0.0.5")
        self.assertEqual(rsp.output, {"providerConfig": "demo-db"})

    def test_reuses_the_password_of_an_existing_admin_secret(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": None,
            "admin-secret": {
                "data": {"username": _b64("demo-db-admin"), "password": _b64("generated-pw")}
            },
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        secret = rsp.desired.resources["admin-secret"].resource
        conn = rsp.desired.resources["connection-secret"].resource
        self.assertEqual(secret["stringData"]["password"], "generated-pw")
        self.assertEqual(conn["stringData"]["password"], "generated-pw")


class OperateDefersToExistingAdminUserTests(unittest.TestCase):
    def test_reads_the_password_from_its_own_admin_users_secret_ref(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": {
                "spec": {
                    "forProvider": {
                        "passwordSecretRef": {
                            "name": "demo-db-admin-credentials",
                            "namespace": "system-database",
                            "key": "password",
                        }
                    }
                }
            },
            "admin-secret": {
                "data": {"username": _b64("demo-db-admin"), "password": _b64("generated-pw")}
            },
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        conn = rsp.desired.resources["connection-secret"].resource
        self.assertEqual(conn["stringData"]["password"], "generated-pw")

    def test_a_consumer_owned_user_is_never_overwritten_with_a_new_secret(self):
        # A consumer already rendered its own demo-db-admin User pointing at
        # a Secret this WatchOperation didn't create.
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": {
                "spec": {
                    "forProvider": {
                        "passwordSecretRef": {
                            "name": "consumer-admin-secret",
                            "namespace": "consumer-ns",
                            "key": "pw",
                        }
                    }
                }
            },
            "admin-secret": {
                "data": {"username": _b64("demo-db-admin"), "pw": _b64("consumer-owned-pw")}
            },
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        # No competing admin-secret was minted for this instance.
        self.assertEqual(rsp.desired.resources["admin-secret"].resource, {})
        conn = rsp.desired.resources["connection-secret"].resource
        self.assertEqual(conn["stringData"]["password"], "consumer-owned-pw")

    def test_waits_when_the_referenced_secret_has_no_matching_key_yet(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": {
                "spec": {
                    "forProvider": {
                        "passwordSecretRef": {
                            "name": "consumer-admin-secret",
                            "namespace": "consumer-ns",
                            "key": "pw",
                        }
                    }
                }
            },
            "admin-secret": {"data": {"username": _b64("demo-db-admin")}},
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        self.assertNotIn("connection-secret", rsp.desired.resources)
        self.assertIn("waiting", rsp.output)

    def test_builds_the_cluster_provider_config_once_fully_resolved(self):
        req = {
            "ops.crossplane.io/watched-resource": _server(),
            "admin-user": {
                "spec": {
                    "forProvider": {
                        "passwordSecretRef": {
                            "name": "demo-db-admin-credentials",
                            "namespace": "system-database",
                            "key": "password",
                        }
                    }
                }
            },
            "admin-secret": {
                "data": {"username": _b64("demo-db-admin"), "password": _b64("generated-pw")}
            },
        }
        rsp = _FakeResponse()

        watch_operation.operate(req, rsp)

        provider_config = rsp.desired.resources["cluster-provider-config"].resource
        self.assertEqual(provider_config["metadata"]["name"], "demo-db")
        self.assertEqual(rsp.output, {"providerConfig": "demo-db"})


if __name__ == "__main__":
    unittest.main()
