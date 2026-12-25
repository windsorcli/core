"""Reconciles MQTTUser claims into the Mosquitto password and ACL files and each user's binding Secret."""

import base64
import hashlib
import json
import os
import re
import secrets
import signal
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

GROUP = "mqtt.windsorcli.dev"
USERS_PATH = "/apis/%s/v1alpha1/mqttusers" % GROUP
NAMESPACES_PATH = "/api/v1/namespaces"
CLIENTS_LABEL = GROUP + "/clients"
USER_LABEL = GROUP + "/user"
ROTATE_ANNOTATION = GROUP + "/rotate"
MANAGED_BY = "mosquitto-driver"
STORE = "mosquitto-passwd"
SECRET_PREFIX = "mqtt-user-"
ISSUER = "private"
PORTS = {"password": 1883, "certificate": 8884}
USERNAME_PATTERN = re.compile(r"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$")
ROOT_PATTERN = re.compile(r"^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,63}$")
FILTER_FIELDS = (
    ("subscribe", ("subscribe",), False),
    ("publish", ("publish",), False),
    ("export_subscribe", ("exports", "subscribe"), True),
    ("export_publish", ("exports", "publish"), True),
)
ITERATIONS = 101
SALT_BYTES = 12
SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
WATCH_TIMEOUT = 300
RESYNC = 300
DEBOUNCE = 1.0
JSON_PATCH = "application/json-patch+json"
MERGE_PATCH = "application/merge-patch+json"


def log(message):
    print(message, flush=True)


def b64(value):
    return base64.b64encode(value.encode()).decode()


def filter_error(topic):
    """Returns the rule a topic filter breaks, or None."""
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


def covers(export, topic):
    """Returns whether the export filter matches every topic that the topic filter matches."""
    wanted, levels = topic.split("/"), export.split("/")
    for i, level in enumerate(levels):
        if level == "#":
            return True
        if i == len(wanted) or wanted[i] == "#" or level not in ("+", wanted[i]):
            return False
    return len(wanted) == len(levels)


def drop_uncovered(users, results):
    """Returns the users whose borrowed filters are all granted to their namespace.

    Records FilterNotExported for the rest.
    """
    while True:
        kept = []
        for user in users:
            missing = next(
                (
                    (field, topic)
                    for field, topic in user["borrowed"]
                    if not any(
                        covers(grant, topic)
                        for other in users
                        for grant in other["borrowers"].get(user["namespace"], {}).get(field, ())
                    )
                ),
                None,
            )
            if missing:
                results[user["key"]] = ("FilterNotExported", '%s: filter "%s" is not covered by an export' % missing)
            else:
                kept.append(user)
        if len(kept) == len(users):
            return kept
        users = kept


def parse_shared_roots(value):
    """Returns the valid roots in a comma-separated list, logging the rest."""
    roots = []
    for root in (r.strip() for r in value.split(",")):
        if not root:
            continue
        if ROOT_PATTERN.match(root):
            roots.append(root)
        else:
            log("ignore shared root %r: does not match %s" % (root, ROOT_PATTERN.pattern))
    return roots


def claim_key(claim):
    return claim["metadata"]["namespace"], claim["metadata"]["name"]


def claim_age(claim):
    return (claim["metadata"].get("creationTimestamp", ""),) + claim_key(claim)


def namespace_age(namespaces, name):
    return namespaces[name], name


def nested_elder(namespaces, name):
    """Returns the oldest labeled namespace that is nested with name and older than it, or None."""
    elders = [
        other
        for other in namespaces
        if other != name
        and (name.startswith(other + "-") or other.startswith(name + "-"))
        and namespace_age(namespaces, other) < namespace_age(namespaces, name)
    ]
    return min(elders, key=lambda n: namespace_age(namespaces, n), default=None)


def parse_user(claim, username, root_owner, shared_roots, root_reserver):
    """Returns (user, None) for a claim that passes every rule, or (None, (reason, message))."""
    key = claim_key(claim)
    spec = claim.get("spec") or {}
    roots = list(spec.get("topicRoots") or [])
    for root in roots:
        if not ROOT_PATTERN.match(root):
            return None, ("InvalidRoot", "root %r does not match %s" % (root, ROOT_PATTERN.pattern))
        if root in shared_roots:
            return None, ("InvalidRoot", "root %s is shared" % root)
        if root_reserver(root) not in (None, key[0]):
            return None, ("RootReserved", "root %s is reserved by namespace %s" % (root, root_reserver(root)))
        if root_owner[root] != key:
            return None, ("RootTaken", "root %s belongs to MQTTUser %s/%s" % ((root,) + root_owner[root]))
    usable = set(roots) | set(shared_roots)
    user = {
        "key": key,
        "uid": claim["metadata"].get("uid", ""),
        "namespace": key[0],
        "name": key[1],
        "username": username,
        "auth": spec.get("auth") or "password",
        "consumer": spec.get("consumer") is True,
        "borrow_all": spec.get("borrowAll") is True,
        "rotate": (claim["metadata"].get("annotations") or {}).get(ROTATE_ANNOTATION, ""),
        "rotation": (claim.get("status") or {}).get("rotation", ""),
        "borrowed": [],
        "borrowers": {},
    }
    if user["auth"] not in PORTS:
        return None, ("InvalidAuth", "auth %r is not password or certificate" % user["auth"])
    if user["consumer"] and user["borrow_all"]:
        return None, ("InvalidFilter", "borrowAll: a consumer cannot borrow")
    for field, path, export in FILTER_FIELDS:
        value = spec
        for part in path:
            value = (value or {}).get(part)
        allowed = set(roots) if export else usable
        user[field] = list(dict.fromkeys(value or []))
        for topic in user[field]:
            error = filter_error(topic)
            if error is None and topic.split("/")[0] not in allowed:
                if export or user["consumer"]:
                    error = "filter %r is outside %s" % (
                        topic,
                        "the user's roots" if export else "the user's roots and the shared roots",
                    )
                else:
                    user["borrowed"].append((field, topic))
            if error:
                return None, ("InvalidFilter", "%s: %s" % (".".join(path), error))
    for i, entry in enumerate((spec.get("exports") or {}).get("borrowers") or []):
        namespace = entry.get("namespace")
        if namespace in user["borrowers"]:
            return None, ("InvalidFilter", "exports.borrowers: namespace %s has more than one entry" % namespace)
        grants = user["borrowers"][namespace] = {}
        for field in ("subscribe", "publish"):
            grants[field] = entry.get(field) or []
            for topic in grants[field]:
                error = filter_error(topic)
                if error is None and topic.split("/")[0] not in roots:
                    error = "filter %r is outside the user's roots" % topic
                if error:
                    return None, ("InvalidFilter", "exports.borrowers[%d].%s: %s" % (i, field, error))
    return user, None


def resolve(claims, namespaces, shared_roots):
    """Returns the valid users, a (reason, message) per claim key, and the auth of each owned username.

    The namespaces map each labeled namespace to its creationTimestamp.
    """
    results, owned, candidates = {}, {}, []
    username_owner, root_owner = {}, {}
    nested = {n: e for n in namespaces if (e := nested_elder(namespaces, n))}
    reservers = [n for n in namespaces if n not in nested]

    def root_reserver(root):
        return next((n for n in reservers if root == n or root.startswith(n + "-")), None)

    for claim in sorted(claims, key=claim_age):
        key = claim_key(claim)
        username = "%s-%s" % key
        if key[0] not in namespaces:
            results[key] = ("NamespaceNotLabeled", "namespace %s lacks the label %s=true" % (key[0], CLIENTS_LABEL))
            continue
        if key[0] in nested:
            results[key] = ("NamespaceNested", "namespace %s is nested with the older namespace %s" % (key[0], nested[key[0]]))
            continue
        if not USERNAME_PATTERN.match(username):
            results[key] = ("InvalidName", "username %s does not match %s" % (username, USERNAME_PATTERN.pattern))
            continue
        if username in username_owner:
            results[key] = ("UsernameTaken", "username %s belongs to MQTTUser %s/%s" % ((username,) + username_owner[username]))
            continue
        username_owner[username] = key
        spec = claim.get("spec") or {}
        owned[username] = spec.get("auth") or "password"
        for root in spec.get("topicRoots") or []:
            if root not in shared_roots and root_reserver(root) in (None, key[0]):
                root_owner.setdefault(root, key)
        candidates.append((claim, username))
    users = []
    for claim, username in candidates:
        user, failure = parse_user(claim, username, root_owner, shared_roots, root_reserver)
        if user:
            users.append(user)
            results[user["key"]] = ("Applied", "")
        else:
            results[claim_key(claim)] = failure
    return drop_uncovered(users, results), results, owned


def render_acl(users):
    """Renders the ACL file, adding the exports of every user to a consumer.

    A borrowAll user gets the exports.borrowers entries that other users have for its namespace.
    """
    users = sorted(users, key=lambda u: u["username"])
    exports = [(u["export_subscribe"], u["export_publish"]) for u in users]
    blocks = []
    for user in users:
        lines = ["user " + user["username"]]
        lines += ["topic read " + t for t in user["subscribe"]]
        lines += ["topic write " + t for t in user["publish"]]
        if user["consumer"]:
            for read, write in exports:
                lines += ["topic read " + t for t in read]
                lines += ["topic write " + t for t in write]
        if user["borrow_all"]:
            for grants in (u["borrowers"].get(user["namespace"], {}) for u in users if u is not user):
                lines += ["topic read " + t for t in grants.get("subscribe", ())]
                lines += ["topic write " + t for t in grants.get("publish", ())]
        blocks.append("\n".join(dict.fromkeys(lines)) + "\n")
    return "\n".join(blocks)


def hash_password(password, salt):
    digest = hashlib.pbkdf2_hmac("sha512", password, salt, ITERATIONS)
    return "$7$%d$%s$%s" % (
        ITERATIONS,
        base64.b64encode(salt).decode(),
        base64.b64encode(digest).decode(),
    )


def mint():
    """Returns a new password and its hash."""
    password = secrets.token_urlsafe(24)
    return password, hash_password(password.encode(), os.urandom(SALT_BYTES))


def render_passwd(store, users):
    """Renders the password file from the stored hash of each password user."""
    names = sorted(u["username"] for u in users if u["auth"] == "password" and u["username"] in store)
    return "".join("%s:%s\n" % (name, store[name]) for name in names)


def binding_data(user, namespace, password=None):
    data = {
        "type": "mqtt",
        "host": "broker.%s.svc" % namespace,
        "port": str(PORTS[user["auth"]]),
        "username": user["username"],
    }
    if password is not None:
        data["password"] = password
    return {k: b64(v) for k, v in data.items()}


def owner_reference(user):
    return {
        "apiVersion": GROUP + "/v1alpha1",
        "kind": "MQTTUser",
        "name": user["name"],
        "uid": user["uid"],
        "controller": True,
    }


def label_test(user):
    return {"op": "test", "path": "/metadata/labels/" + USER_LABEL.replace("/", "~1"), "value": user["username"]}


def certificate(user):
    secret_name = SECRET_PREFIX + user["name"]
    labels = {USER_LABEL: user["username"], "app.kubernetes.io/managed-by": MANAGED_BY}
    return {
        "apiVersion": "cert-manager.io/v1",
        "kind": "Certificate",
        "metadata": {
            "name": secret_name,
            "namespace": user["namespace"],
            "labels": labels,
            "ownerReferences": [owner_reference(user)],
        },
        "spec": {
            "secretName": secret_name,
            "commonName": user["username"],
            "duration": "720h",
            "usages": ["digital signature", "client auth"],
            "privateKey": {"algorithm": "ECDSA", "size": 256, "rotationPolicy": "Always"},
            "issuerRef": {"group": "cert-manager.io", "kind": "ClusterIssuer", "name": ISSUER},
            "secretTemplate": {"labels": labels},
        },
    }


def desired_status(claim, username, reason, message, rotation, now):
    """Returns the status to patch onto a claim, or None when it already holds it."""
    current = claim.get("status") or {}
    generation = claim["metadata"].get("generation")
    ready = "True" if reason == "Applied" else "False"
    previous = next((c for c in current.get("conditions") or [] if c.get("type") == "Ready"), {})
    condition = {
        "type": "Ready",
        "status": ready,
        "reason": reason,
        "message": message,
        "observedGeneration": generation,
        "lastTransitionTime": previous.get("lastTransitionTime")
        if previous.get("status") == ready and previous.get("lastTransitionTime")
        else now,
    }
    status = {
        "username": username,
        "secretName": SECRET_PREFIX + claim["metadata"]["name"],
        "observedGeneration": generation,
        "conditions": [condition],
    }
    if rotation is not None:
        status["rotation"] = rotation
    if all(current.get(k) == v for k, v in status.items()):
        return None
    return status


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
        """Returns (status, object), with no object for 404, 409, and 422."""
        try:
            with self.open(method, path, body=body, content_type=content_type) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as e:
            if e.code in (404, 409, 422):
                return e.code, None
            raise RuntimeError("%s %s: %d %s" % (method, path, e.code, e.read()[:256].decode(errors="replace")))

    def list(self, path, params=None):
        with self.open("GET", path, params=params) as response:
            return json.load(response)["items"]


def watch(api, path, params, changed):
    """Sets changed on each event at path, reconnecting with backoff."""
    version, backoff = "", 1
    while True:
        try:
            query = dict(params, watch="1", allowWatchBookmarks="true", timeoutSeconds=WATCH_TIMEOUT)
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


class Driver:
    def __init__(self, api, namespace, auth_dir, tls_dir, shared_roots):
        self.api = api
        self.namespace = namespace
        self.auth_dir = auth_dir
        self.tls_dir = tls_dir
        self.shared_roots = shared_roots
        self.tls_digest = None
        self.store_path = "/api/v1/namespaces/%s/secrets/%s" % (namespace, STORE)

    def secrets_path(self, namespace):
        return "/api/v1/namespaces/%s/secrets" % namespace

    def load_store(self):
        """Returns the stored hash per username and the store Secret, creating it when absent."""
        status, secret = self.api.request("GET", self.store_path)
        if status == 404:
            body = {
                "apiVersion": "v1",
                "kind": "Secret",
                "metadata": {"name": STORE, "labels": {"app.kubernetes.io/managed-by": MANAGED_BY}},
                "type": "Opaque",
            }
            status, secret = self.api.request("POST", self.secrets_path(self.namespace), body)
            if status != 201:
                raise RuntimeError("create Secret %s: %d" % (STORE, status))
        data = secret.get("data") or {}
        return {k: base64.b64decode(v).decode() for k, v in data.items()}, secret

    def save_store(self, store, secret):
        secret["data"] = {k: b64(v) for k, v in store.items()}
        status, _ = self.api.request("PUT", self.store_path, secret)
        if status != 200:
            raise RuntimeError("update Secret %s: %d" % (STORE, status))

    def binding_secret(self, user, password):
        return {
            "apiVersion": "v1",
            "kind": "Secret",
            "metadata": {
                "name": SECRET_PREFIX + user["name"],
                "namespace": user["namespace"],
                "labels": {USER_LABEL: user["username"], "app.kubernetes.io/managed-by": MANAGED_BY},
                "ownerReferences": [owner_reference(user)],
            },
            "type": "servicebinding.io/mqtt",
            "data": binding_data(user, self.namespace, password),
        }

    def write_binding(self, user, password, replace):
        """Writes the binding Secret and returns created, kept, or conflict."""
        body = self.binding_secret(user, password)
        status, _ = self.api.request("POST", self.secrets_path(user["namespace"]), body)
        if status == 201:
            return "created"
        ops = [label_test(user)]
        if replace:
            ops.append({"op": "add", "path": "/data", "value": body["data"]})
        path = "%s/%s" % (self.secrets_path(user["namespace"]), body["metadata"]["name"])
        status, _ = self.api.request("PATCH", path, ops, JSON_PATCH)
        if status == 422:
            return "conflict"
        if status != 200:
            raise RuntimeError("patch Secret %s/%s: %d" % (user["namespace"], body["metadata"]["name"], status))
        return "kept"

    def apply_certificate(self, user):
        """Applies the client Certificate and the binding keys of its Secret."""
        body = certificate(user)
        path = "/apis/cert-manager.io/v1/namespaces/%s/certificates" % user["namespace"]
        status, _ = self.api.request("POST", path, body)
        if status == 409:
            status, _ = self.api.request("PATCH", path + "/" + body["metadata"]["name"], [label_test(user)], JSON_PATCH)
            if status == 422:
                return "SecretConflict", "Certificate %s belongs to another owner" % body["metadata"]["name"]
        ops = [label_test(user)] + [
            {"op": "add", "path": "/data/" + k, "value": v} for k, v in binding_data(user, self.namespace).items()
        ]
        secret_path = "%s/%s" % (self.secrets_path(user["namespace"]), body["spec"]["secretName"])
        status, _ = self.api.request("PATCH", secret_path, ops, JSON_PATCH)
        if status in (404, 422):
            return "CertificatePending", "Secret %s has no issued certificate yet" % body["spec"]["secretName"]
        return "Applied", ""

    def tls_changed(self):
        try:
            with open(os.path.join(self.tls_dir, "tls.crt"), "rb") as f:
                digest = hashlib.sha256(f.read()).hexdigest()
        except FileNotFoundError:
            return False
        changed = self.tls_digest is not None and digest != self.tls_digest
        self.tls_digest = digest
        return changed

    def sync(self):
        claims = self.api.list(USERS_PATH)
        labeled = self.api.list(NAMESPACES_PATH, {"labelSelector": CLIENTS_LABEL + "=true"})
        users, results, owned = resolve(
            claims,
            {n["metadata"]["name"]: n["metadata"].get("creationTimestamp", "") for n in labeled},
            self.shared_roots,
        )
        store, store_secret = self.load_store()
        kept = {u: h for u, h in store.items() if owned.get(u) == "password"}
        rotations, pending = {}, []
        for user in (u for u in users if u["auth"] == "password"):
            if user["username"] not in store or user["rotate"] != user["rotation"]:
                password, kept[user["username"]] = mint()
                pending.append((user, password))
                continue
            password, digest = mint()
            outcome = self.write_binding(user, password, replace=False)
            if outcome == "created":
                kept[user["username"]] = digest
            elif outcome == "conflict":
                results[user["key"]] = ("SecretConflict", "Secret %s%s belongs to another owner" % (SECRET_PREFIX, user["name"]))
        if kept != store:
            self.save_store(kept, store_secret)
        ready = drop_uncovered([u for u in users if results[u["key"]][0] == "Applied"], results)
        passwd = write_if_changed(os.path.join(self.auth_dir, "passwd"), render_passwd(kept, ready))
        acl = write_if_changed(os.path.join(self.auth_dir, "acl"), render_acl(ready))
        tls = self.tls_changed()
        if passwd or acl or tls:
            log("applied %d users" % len(ready))
            reload_broker()
        for user, password in pending:
            if self.write_binding(user, password, replace=True) == "conflict":
                results[user["key"]] = ("SecretConflict", "Secret %s%s belongs to another owner" % (SECRET_PREFIX, user["name"]))
            else:
                rotations[user["key"]] = user["rotate"]
        for user in (u for u in ready if u["auth"] == "certificate"):
            results[user["key"]] = self.apply_certificate(user)
        now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        for claim in claims:
            key = claim_key(claim)
            reason, message = results[key]
            rotation = rotations.get(key)
            if rotation is None and (claim.get("spec") or {}).get("auth", "password") == "password":
                rotation = (claim.get("status") or {}).get("rotation", "")
            status = desired_status(claim, "%s-%s" % key, reason, message, rotation, now)
            if status is None:
                continue
            path = "/apis/%s/v1alpha1/namespaces/%s/mqttusers/%s/status" % ((GROUP,) + key)
            self.api.request("PATCH", path, {"status": status}, MERGE_PATCH)
            if reason not in ("Applied", "CertificatePending"):
                log("skip %s/%s: %s: %s" % (key + (reason, message)))


def main():
    namespace = os.environ["NAMESPACE"]
    driver = Driver(
        Api(),
        namespace,
        os.environ.get("AUTH_DIR", "/mosquitto/auth"),
        os.environ.get("TLS_DIR", "/mosquitto/tls"),
        parse_shared_roots(os.environ.get("SHARED_ROOTS", "")),
    )
    changed = threading.Event()
    for path, params in ((USERS_PATH, {}), (NAMESPACES_PATH, {"labelSelector": CLIENTS_LABEL + "=true"})):
        threading.Thread(target=watch, args=(driver.api, path, params, changed), daemon=True).start()
    backoff = 1
    changed.set()
    while True:
        changed.wait(RESYNC)
        time.sleep(DEBOUNCE)
        changed.clear()
        try:
            driver.sync()
            backoff = 1
        except Exception as e:
            log("sync: %s" % e)
            changed.set()
            time.sleep(backoff)
            backoff = min(backoff * 2, 60)


if __name__ == "__main__":
    sys.exit(main())
