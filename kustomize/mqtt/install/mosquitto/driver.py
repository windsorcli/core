"""Writes the Mosquitto password and ACL files from the MQTT client ConfigMaps and Secrets."""

import base64
import hashlib
import json
import os
import re
import signal
import ssl
import sys
import threading
import time
import urllib.parse
import urllib.request

LABEL = "mqtt.windsorcli.dev/client"
NAME_PATTERN = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")
LIST_KEYS = ("subscribe", "publish", "export_subscribe", "export_publish")
ITERATIONS = 101
SALT_BYTES = 12
SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
WATCH_TIMEOUT = 300
DEBOUNCE = 1.0


def log(message):
    print(message, flush=True)


def filter_error(topic):
    """Returns the contract rule a topic filter breaks, or None."""
    if topic.startswith("$"):
        return "filter %r starts with $" % topic
    if set(topic.split("/")[:-1]) <= {"+"} and topic.split("/")[-1] == "#":
        return "filter %r matches every topic" % topic
    if len(topic.encode("utf-8")) > 65535:
        return "filter %r is longer than 65535 bytes" % topic[:32]
    if any(ord(c) < 32 or ord(c) == 127 for c in topic):
        return "filter %r has a control character" % topic
    levels = topic.split("/")
    for i, level in enumerate(levels):
        if "#" in level and (level != "#" or i != len(levels) - 1):
            return "filter %r has a # that is not the whole last level" % topic
        if "+" in level and level != "+":
            return "filter %r has a + that is not a whole level" % topic
    return None


def parse_filters(value):
    return [line.strip() for line in (value or "").splitlines() if line.strip()]


def parse_identity(name, configmap, secret):
    """Returns (identity, None) for a valid client or (None, rule) for one that breaks a rule."""
    if not NAME_PATTERN.match(name):
        return None, "name does not match %s" % NAME_PATTERN.pattern
    expected = "mqtt-client-" + name
    if configmap is None:
        return None, "no ConfigMap %s" % expected
    if secret is None:
        return None, "no Secret %s" % expected
    if configmap["metadata"]["name"] != expected:
        return None, "ConfigMap name is not %s" % expected
    if secret["metadata"]["name"] != expected:
        return None, "Secret name is not %s" % expected
    encoded = (secret.get("data") or {}).get("password")
    if not encoded:
        return None, "Secret has no password key"
    data = configmap.get("data") or {}
    consumer = data.get("consumer", "false").strip()
    if consumer not in ("true", "false"):
        return None, "consumer is not true or false"
    identity = {"name": name, "password": base64.b64decode(encoded), "consumer": consumer == "true"}
    for key in LIST_KEYS:
        identity[key] = parse_filters(data.get(key))
        for topic in identity[key]:
            error = filter_error(topic)
            if error:
                return None, "%s: %s" % (key, error)
    return identity, None


def load_identities(configmaps, secrets):
    """Returns the valid identities sorted by name and the (name, rule) pairs of the skipped ones."""
    by_name = {}
    for kind, items in (("configmap", configmaps), ("secret", secrets)):
        for item in items:
            name = (item["metadata"].get("labels") or {}).get(LABEL, "")
            by_name.setdefault(name, {})
            if kind in by_name[name]:
                by_name[name]["duplicate"] = True
            by_name[name][kind] = item
    identities, skipped = [], []
    for name in sorted(by_name):
        objects = by_name[name]
        if objects.get("duplicate"):
            skipped.append((name, "two objects of one kind have the label value %s" % name))
            continue
        identity, rule = parse_identity(name, objects.get("configmap"), objects.get("secret"))
        if identity:
            identities.append(identity)
        else:
            skipped.append((name, rule))
    return identities, skipped


def unique(lines):
    return list(dict.fromkeys(lines))


def render_acl(identities):
    exports = [(i["export_subscribe"], i["export_publish"]) for i in identities]
    blocks = []
    for identity in identities:
        lines = ["user " + identity["name"]]
        lines += ["topic read " + t for t in identity["subscribe"]]
        lines += ["topic write " + t for t in identity["publish"]]
        if identity["consumer"]:
            for read, write in exports:
                lines += ["topic read " + t for t in read]
                lines += ["topic write " + t for t in write]
        blocks.append("\n".join(unique(lines)) + "\n")
    return "\n".join(blocks)


def hash_password(password, salt):
    digest = hashlib.pbkdf2_hmac("sha512", password, salt, ITERATIONS)
    return "$7$%d$%s$%s" % (
        ITERATIONS,
        base64.b64encode(salt).decode(),
        base64.b64encode(digest).decode(),
    )


def render_passwd(identities, salts):
    """Renders the password file, reusing the salt in salts while a name keeps its password."""
    lines = []
    for identity in identities:
        name, password = identity["name"], identity["password"]
        cached = salts.get(name)
        if cached is None or cached[0] != password:
            cached = (password, os.urandom(SALT_BYTES))
            salts[name] = cached
        lines.append("%s:%s" % (name, hash_password(password, cached[1])))
    for name in set(salts) - {i["name"] for i in identities}:
        del salts[name]
    return "".join(line + "\n" for line in lines)


class Api:
    def __init__(self, namespace):
        host = os.environ["KUBERNETES_SERVICE_HOST"]
        if ":" in host:
            host = "[%s]" % host
        self.base = "https://%s:%s/api/v1/namespaces/%s/" % (
            host,
            os.environ.get("KUBERNETES_SERVICE_PORT", "443"),
            namespace,
        )
        self.context = ssl.create_default_context(cafile=os.path.join(SA_DIR, "ca.crt"))

    def open(self, resource, params, timeout):
        query = urllib.parse.urlencode(dict(params, labelSelector=LABEL))
        with open(os.path.join(SA_DIR, "token")) as f:
            token = f.read().strip()
        request = urllib.request.Request(
            self.base + resource + "?" + query,
            headers={"Authorization": "Bearer " + token},
        )
        return urllib.request.urlopen(request, context=self.context, timeout=timeout)

    def list(self, resource):
        with self.open(resource, {}, 30) as response:
            return json.load(response)["items"]


def watch(api, resource, changed):
    """Sets changed on each event of resource, reconnecting with backoff."""
    version, backoff = "", 1
    while True:
        try:
            params = {"watch": "1", "allowWatchBookmarks": "true", "timeoutSeconds": WATCH_TIMEOUT}
            if version:
                params["resourceVersion"] = version
            with api.open(resource, params, WATCH_TIMEOUT + 30) as response:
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
            log("watch %s: %s" % (resource, e))
            version = ""
            changed.set()
            time.sleep(backoff)
            backoff = min(backoff * 2, 60)


def write_if_changed(path, content):
    try:
        with open(path) as f:
            if f.read() == content:
                return False
    except FileNotFoundError:
        pass
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(content)
    os.replace(tmp, path)
    return True


def reload_broker():
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/comm" % pid) as f:
                if f.read().strip() == "mosquitto":
                    os.kill(int(pid), signal.SIGHUP)
                    log("sent SIGHUP to mosquitto pid %s" % pid)
        except (FileNotFoundError, ProcessLookupError):
            continue


def sync(api, auth_dir, salts, last_skipped):
    identities, skipped = load_identities(api.list("configmaps"), api.list("secrets"))
    if skipped != last_skipped:
        for name, rule in skipped:
            log("skip %s: %s" % (name, rule))
    passwd = write_if_changed(os.path.join(auth_dir, "passwd"), render_passwd(identities, salts))
    acl = write_if_changed(os.path.join(auth_dir, "acl"), render_acl(identities))
    if passwd or acl:
        log("wrote %d identities" % len(identities))
        reload_broker()
    return skipped


def main():
    api = Api(os.environ["NAMESPACE"])
    auth_dir = os.environ.get("AUTH_DIR", "/mosquitto/auth")
    changed = threading.Event()
    for resource in ("configmaps", "secrets"):
        threading.Thread(target=watch, args=(api, resource, changed), daemon=True).start()
    salts, skipped, backoff = {}, None, 1
    changed.set()
    while True:
        changed.wait()
        time.sleep(DEBOUNCE)
        changed.clear()
        try:
            skipped = sync(api, auth_dir, salts, skipped)
            backoff = 1
        except Exception as e:
            log("sync: %s" % e)
            changed.set()
            time.sleep(backoff)
            backoff = min(backoff * 2, 60)


if __name__ == "__main__":
    sys.exit(main())
