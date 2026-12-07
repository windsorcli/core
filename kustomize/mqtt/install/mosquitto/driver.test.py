import base64
import hashlib
import importlib.util
import os
import unittest

spec = importlib.util.spec_from_file_location(
    "driver", os.path.join(os.path.dirname(os.path.abspath(__file__)), "driver.py")
)
driver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(driver)


def configmap(name, data, object_name=None):
    return {
        "metadata": {
            "name": object_name or "mqtt-client-" + name,
            "labels": {driver.LABEL: name},
        },
        "data": data,
    }


def secret(name, password):
    return {
        "metadata": {"name": "mqtt-client-" + name, "labels": {driver.LABEL: name}},
        "data": {"password": base64.b64encode(password.encode()).decode()},
    }


CONFIGMAPS = [
    configmap(
        "tuya2mqtt",
        {
            "subscribe": "tuya2mqtt/+/+/set\n",
            "publish": "tuya2mqtt/#\nhomeassistant/#\n",
            "export_subscribe": "tuya2mqtt/#\n",
            "export_publish": "tuya2mqtt/+/+/set\n",
        },
    ),
    configmap(
        "lutron2mqtt",
        {
            "subscribe": "lutron2mqtt/+/set",
            "publish": "lutron2mqtt/#",
            "export_subscribe": "lutron2mqtt/#",
            "export_publish": "lutron2mqtt/+/set",
        },
    ),
    configmap("homeassistant", {"subscribe": "homeassistant/#", "consumer": "true"}),
    configmap("automations", {"subscribe": "automations/#", "publish": "automations/#", "consumer": "false"}),
    configmap("rogue", {"subscribe": "#", "consumer": "true"}),
]

SECRETS = [secret(c["metadata"]["labels"][driver.LABEL], "pw-" + c["metadata"]["name"]) for c in CONFIGMAPS]


class LoadIdentitiesTest(unittest.TestCase):
    def test_skips_only_the_invalid_identity(self):
        identities, skipped = driver.load_identities(CONFIGMAPS, SECRETS)
        self.assertEqual(
            [i["name"] for i in identities],
            ["automations", "homeassistant", "lutron2mqtt", "tuya2mqtt"],
        )
        self.assertEqual(skipped, [("rogue", "subscribe: filter '#' matches every topic")])

    def test_skips_a_client_without_a_secret(self):
        _, skipped = driver.load_identities([configmap("solo", {})], [])
        self.assertEqual(skipped, [("solo", "no Secret mqtt-client-solo")])

    def test_skips_a_mismatched_object_name(self):
        _, skipped = driver.load_identities(
            [configmap("ha", {}, object_name="mqtt-client-other")], [secret("ha", "x")]
        )
        self.assertEqual(skipped, [("ha", "ConfigMap name is not mqtt-client-ha")])

    def test_skips_a_bad_name(self):
        _, skipped = driver.load_identities([configmap("Bad_Name", {})], [secret("Bad_Name", "x")])
        self.assertEqual(skipped[0][0], "Bad_Name")
        self.assertTrue(skipped[0][1].startswith("name does not match"))

    def test_skips_a_bad_consumer_value(self):
        _, skipped = driver.load_identities([configmap("ha", {"consumer": "yes"})], [secret("ha", "x")])
        self.assertEqual(skipped, [("ha", "consumer is not true or false")])


class FilterErrorTest(unittest.TestCase):
    def test_accepts_well_formed_filters(self):
        for topic in ("a/b", "a/+/c", "a/#", "+/a", "a/b/+", "+/a/#"):
            self.assertIsNone(driver.filter_error(topic), topic)

    def test_rejects_broken_filters(self):
        for topic in ("$SYS/#", "#", "+/#", "+/+/#", "+/+/+/#", "a/#/b", "a/b#", "a+/b", "a/\x00"):
            self.assertIsNotNone(driver.filter_error(topic), topic)


class RenderAclTest(unittest.TestCase):
    def test_writes_exact_lines(self):
        identities, _ = driver.load_identities(CONFIGMAPS, SECRETS)
        self.assertEqual(
            driver.render_acl(identities),
            "user automations\n"
            "topic read automations/#\n"
            "topic write automations/#\n"
            "\n"
            "user homeassistant\n"
            "topic read homeassistant/#\n"
            "topic read lutron2mqtt/#\n"
            "topic write lutron2mqtt/+/set\n"
            "topic read tuya2mqtt/#\n"
            "topic write tuya2mqtt/+/+/set\n"
            "\n"
            "user lutron2mqtt\n"
            "topic read lutron2mqtt/+/set\n"
            "topic write lutron2mqtt/#\n"
            "\n"
            "user tuya2mqtt\n"
            "topic read tuya2mqtt/+/+/set\n"
            "topic write tuya2mqtt/#\n"
            "topic write homeassistant/#\n",
        )

    def test_writes_an_empty_file_without_identities(self):
        self.assertEqual(driver.render_acl([]), "")


class RenderPasswdTest(unittest.TestCase):
    def test_hash_matches_pbkdf2_sha512(self):
        salt = bytes(range(12))
        line = driver.hash_password(b"secret", salt)
        _, kind, iterations, salt_b64, hash_b64 = line.split("$")
        self.assertEqual((kind, iterations), ("7", "101"))
        self.assertEqual(base64.b64decode(salt_b64), salt)
        self.assertEqual(
            base64.b64decode(hash_b64),
            hashlib.pbkdf2_hmac("sha512", b"secret", salt, 101),
        )

    def test_keeps_the_salt_while_the_password_stays(self):
        identities, _ = driver.load_identities(CONFIGMAPS, SECRETS)
        salts = {}
        first = driver.render_passwd(identities, salts)
        self.assertEqual(driver.render_passwd(identities, salts), first)
        self.assertEqual(
            [line.split(":")[0] for line in first.splitlines()],
            ["automations", "homeassistant", "lutron2mqtt", "tuya2mqtt"],
        )
        identities[0]["password"] = b"changed"
        second = driver.render_passwd(identities, salts)
        self.assertNotEqual(second.splitlines()[0], first.splitlines()[0])
        self.assertEqual(second.splitlines()[1:], first.splitlines()[1:])

    def test_drops_the_salt_of_a_removed_identity(self):
        identities, _ = driver.load_identities(CONFIGMAPS, SECRETS)
        salts = {}
        driver.render_passwd(identities, salts)
        driver.render_passwd(identities[1:], salts)
        self.assertNotIn("automations", salts)


if __name__ == "__main__":
    unittest.main()
