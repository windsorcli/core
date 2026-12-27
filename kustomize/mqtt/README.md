---
title: MQTT
description: Mosquitto MQTT broker that issues credentials and ACLs from MQTTUser resources.
---

An MQTT broker at `broker.system-mqtt.svc`, with no anonymous access. A client
declares an `MQTTUser` in its own namespace. The broker's driver issues the
client's credentials into a Secret beside it and applies its topic filters
without a restart.

| Port | Listener | Credential |
|---|---|---|
| 1883 | Plain TCP | Password |
| 8883 | TLS | Password |
| 8884 | Mutual TLS | Client certificate |

The default and only driver is `mosquitto`. A later driver reads the same
`MQTTUser` resources and keeps the same Service name and ports.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph ns[system-mqtt]
    deploy[Deployment mosquitto]
    driver[Container driver<br/>native sidecar]
    broker[Container mosquitto]
    auth[(emptyDir auth<br/>passwd + acl)]
    store[(Secret mosquitto-passwd)]
    tls[(Secret mosquitto-tls)]
    pvc[(PVC mosquitto-data)]
    svc[Service broker<br/>:1883 :8883 :8884]
  end

  subgraph app[client namespace]
    claim[MQTTUser]
    binding[Secret mqtt-user-name]
    client[Pod]
  end

  subgraph gw[system-gateway]
    envoy[internal Gateway<br/>:8883 :8884]
  end

  flux ==> deploy
  deploy --> driver
  deploy --> broker
  driver -.watches.-> claim
  driver -->|writes| binding
  driver -->|hashes| store
  driver -->|writes| auth
  driver -.SIGHUP.-> broker
  broker -->|reads| auth
  broker -->|reads| tls
  broker --> pvc
  svc --> broker
  client -->|reads| binding
  client -->|MQTT| svc
  envoy -->|TCPRoute| svc
```

The `driver` sidecar watches `MQTTUser` resources and namespaces, keeps the
password hashes in the `mosquitto-passwd` Secret, and writes the Mosquitto
password file and ACL file to a memory-backed `emptyDir`. It sends `SIGHUP`
to Mosquitto when either file or the server certificate changes. Mosquitto
starts only after the first ACL file exists. Retained messages and persistent
sessions live on the `mosquitto-data` PVC.

The server certificate `mosquitto-tls` comes from the `private` ClusterIssuer.
When the internal gateway exposes the broker, its SANs add
`mqtt.<dns.private_domain>` and `gateway.internal.ip`.

## Recipes

### Enable the broker

```yaml
mqtt:
  enabled: true
```

### Put the broker volume on a named StorageClass

```yaml
mqtt:
  enabled: true
  storage_class: fast
```

Without `storage_class`, the claim uses `replicated` on `topology: ha` with a replicated storage driver, and the default StorageClass otherwise.

### Share topic roots between every client

```yaml
mqtt:
  enabled: true
  shared_roots:
    - homeassistant
```

Every `MQTTUser` may use a shared root in `publish` and `subscribe`, and none
may claim it.

### Expose the broker outside the cluster

The internal Envoy gateway carries ports 8883 and 8884 when it is a
LoadBalancer. A NodePort internal gateway carries them when
`gateway.internal.node_ports` maps both:

```yaml
gateway:
  internal:
    node_ports:
      "8883": 30883
      "8884": 30884
```

Port 1883 stays in-cluster. The `cilium` gateway driver does not expose the
broker.

### Declare a client

A client's namespace MUST carry the label `mqtt.windsorcli.dev/clients: "true"`.
The driver ignores an `MQTTUser` anywhere else, and the broker's
NetworkPolicy admits only pods from labeled namespaces.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tuya
  labels:
    mqtt.windsorcli.dev/clients: "true"
---
apiVersion: mqtt.windsorcli.dev/v1alpha1
kind: MQTTUser
metadata:
  name: bridge
  namespace: tuya
spec:
  topicRoots:
    - tuya2mqtt
  subscribe:
    - tuya2mqtt/+/+/set
  publish:
    - tuya2mqtt/#
  exports:
    subscribe:
      - tuya2mqtt/#
    publish:
      - tuya2mqtt/+/+/set
    borrowers:
      - namespace: automations
        subscribe:
          - tuya2mqtt/+/+/state
        publish:
          - tuya2mqtt/+/+/set
```

The broker user name is `<namespace>-<name>`, here `tuya-bridge`. The fields
are below.

| Field | Content |
|---|---|
| `auth` | `password` (default) or `certificate`. Immutable. |
| `topicRoots` | First topic levels this user owns. Each root has one owner in the cluster. |
| `subscribe` | Filters the user can read. The first level MUST be one of its own roots or a shared root, unless the filter is [borrowed](#borrow-exported-filters). |
| `publish` | Filters the user can write, under the same rule as `subscribe`. |
| `exports.subscribe` | Filters under this user's roots that each consumer can read. |
| `exports.publish` | Filters under this user's roots that each consumer can write. |
| `exports.borrowers` | Entries of `namespace`, `subscribe`, and `publish`: filters under this user's roots that users in the namespace can borrow. |
| `consumer` | `true` also grants the exports of every ready user. Default `false`. |
| `borrowAll` | `true` also grants [every filter](#borrow-every-filter) that other ready users list for this namespace in `exports.borrowers`. MUST NOT be `true` on a consumer. Default `false`. |

When two claims want the same topic root, the oldest claim owns it and the
other reports `Ready=False` with the reason `RootTaken`.

#### Namespace names

Two labeled namespaces are nested when the name of one starts with the name of
the other and a `-`, such as `automations` and `automations-pico`. The driver
applies no user in the younger namespace of a nested pair. The age is the
`creationTimestamp` of the namespace, and the name breaks a tie. Each
`MQTTUser` there reports `Ready=False`, the reason `NamespaceNested`, and a
message that names the older namespace. Remove the label
`mqtt.windsorcli.dev/clients` from one of the two namespaces to clear it.

A labeled namespace `M` owns each topic root that is `M` or starts with `M-`.
Only a user in `M` can claim such a root. A user in another namespace that
claims it reports `Ready=False` and the reason `RootReserved`. The oldest
claim still decides between two users in `M`. The other users stay in force.

### Borrow exported filters

A user with `consumer: false` MAY list filters under another user's roots in
its own `subscribe` and `publish`, when that user's `exports.borrowers` has an
entry for its namespace. This client reads one device of the `tuya` bridge
above and sends it commands:

```yaml
apiVersion: mqtt.windsorcli.dev/v1alpha1
kind: MQTTUser
metadata:
  name: porch-light
  namespace: automations
spec:
  subscribe:
    - tuya2mqtt/porch/light/state
  publish:
    - tuya2mqtt/porch/light/set
```

One filter in a ready user's entry for the namespace MUST cover the whole
borrowed filter, in the same direction. It covers the filter when it matches
every topic that the filter matches. For the entry filter `tuya2mqtt/+/+/set`:

| Borrowed filter | Covered |
|---|---|
| `tuya2mqtt/porch/light/set` | Yes |
| `tuya2mqtt/+/light/set` | Yes |
| `tuya2mqtt/porch/#` | No, `#` matches more levels than `+/set` |
| `tuya2mqtt/porch/light` | No, the filter stops a level short |

A user with an uncovered filter reports `FilterNotExported` and gets no
access. Removing an entry or its owner does the same to each borrower, which
becomes ready again when the entry returns. With no entry for a namespace, none
of its users can borrow, whatever `exports.subscribe` and `exports.publish`
list. Two entries for one namespace are `InvalidFilter` for the owner. A
consumer cannot borrow, because it already gets every export.

#### Borrow every filter

A user with `borrowAll: true` gets the filters in each `exports.borrowers`
entry for its namespace, from every other ready user, and does not list them:

```yaml
apiVersion: mqtt.windsorcli.dev/v1alpha1
kind: MQTTUser
metadata:
  name: rules-engine
  namespace: automations
spec:
  borrowAll: true
```

It can read the entry's `subscribe` filters and write its `publish` filters.
It gets nothing from `exports.subscribe`, `exports.publish`, or an entry for
another namespace. The driver updates its access when an exporter adds,
changes, or removes an entry. While an exporter is not ready, the user loses
that exporter's filters and stays ready.

Filters in the user's own `subscribe` and `publish` still follow the rules
above, and an uncovered one is `FilterNotExported`. The API server rejects an
`MQTTUser` that sets both `borrowAll` and `consumer` to `true`.

Any user in the namespace can set `borrowAll`, so an owner MUST list only
filters that every user in that namespace may use.

### Read the credentials

A `password` user gets a Secret named `mqtt-user-<name>` of type
`servicebinding.io/mqtt`, with the keys `type`, `host`, `port` (1883),
`username`, and `password`. Connect on 8883 instead of 1883 to use TLS with
the same password, trusting the private CA.

A `certificate` user gets a cert-manager Certificate named `mqtt-user-<name>`
whose common name is the user name. Its Secret carries `tls.crt`, `tls.key`,
`ca.crt`, `type`, `host`, `port` (8884), and `username`.

### Rotate a password

Set the annotation `mqtt.windsorcli.dev/rotate` on the `MQTTUser` to a new
value. The driver mints a new password and rewrites the Secret.

## Operations

- `kubectl get mqttusers -A` lists each user with its `Ready` status and reason. The reasons are `NamespaceNotLabeled`, `NamespaceNested`, `InvalidName`, `UsernameTaken`, `InvalidAuth`, `InvalidRoot`, `RootReserved`, `RootTaken`, `InvalidFilter`, `FilterNotExported`, `SecretConflict`, and `CertificatePending`.
- A filter that starts with `$`, consists only of `+` levels followed by a final `#`, or places a wildcard inside a level is `InvalidFilter`. The other users stay in force.
- `SecretConflict` means a Secret named `mqtt-user-<name>` exists without the driver's label. Delete or rename it.
- If the pod stays in `Init`, the driver has not reached the Kubernetes API. Its log names the failing request.
- A changed topic filter applies on reload.
- The reload after a password rotates, or after an `MQTTUser` is deleted, disconnects that user's password clients and refuses the old password. Other users stay connected. Mosquitto sends no MQTT 5 reason code, so the client sees only a closed connection.
- A rotated client cannot reconnect until it has the new password. The driver rewrites the Secret after the reload, and the kubelet updates a mounted Secret in less than about 2 minutes. A client SHOULD read the Secret files again before each connect.
- The broker keeps the session state of a deleted user until the session expires.
- A certificate client on 8884 stays connected after its `MQTTUser` is deleted, because the broker does not check the certificate's user name against a list.
- The broker disconnects a client that sends a packet over 1 MiB, or a publish that would take its heap past 100 MB. It saves retained messages and persistent sessions to the PVC every 5 minutes and on shutdown.

### Client limits

Every client gets the same limits. Mosquitto has no per-user limit and no limit on publish rate.

| Option | Value | At the limit |
|---|---|---|
| `max_inflight_messages` | 20 | Further QoS 1 and 2 messages wait in the client's queue. |
| `max_inflight_bytes` | 1 MiB | Same as above. |
| `max_queued_messages` | 1000 | The broker drops new messages for that client. |
| `max_queued_bytes` | 4 MiB | Same as above. |
| `persistent_client_expiration` | 1 day | The broker removes the session of a client that stays away longer, with its subscriptions and queued messages. An MQTT 5 client can only ask for a shorter time. |

A dropped message is lost to that client. The publisher gets no error, and
other subscribers still receive it. The broker logs
`Outgoing messages are being dropped for client <id>.` A connected client can
also hit the queue limit when a burst arrives faster than it acknowledges.

## Security

- The `system-mqtt` namespace enforces the `restricted` Pod Security level. Every container runs as uid 1883 with a read-only root filesystem and no capabilities.
- The driver's ClusterRole grants `create` and `patch` on Secrets and cert-manager Certificates in every namespace. Only the driver mounts a service account token.
- Any namespace that can create an `MQTTUser` can mint a client certificate from the `private` ClusterIssuer, with a common name fixed to its own user name.
- The password store and file hold PBKDF2-SHA512 hashes. The password file has mode `0600`, on a memory-backed volume.
- The NetworkPolicy admits ports 1883, 8883, and 8884 only from pods in namespaces labeled `mqtt.windsorcli.dev/clients: "true"`, plus 8883 and 8884 from the internal gateway when it exposes the broker.
- The driver publishes no DNS record for `mqtt.<dns.private_domain>`.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `mqtt_storage_class` | `mosquitto/storage-class` is enabled | StorageClass of the `mosquitto-data` PVC. |
| `mqtt_shared_roots` | always | Comma list of `mqtt.shared_roots`. |
| `mqtt_server_dns_names` | always | JSON list of DNS SANs on `mosquitto-tls`. |
| `mqtt_server_ip_addresses` | always | JSON list of IP SANs on `mosquitto-tls`. |

## Components

### `mosquitto`

_Enabled when `mqtt.driver == 'mosquitto'`._

The Mosquitto Deployment with its `driver` sidecar, the `broker` Service, the `mosquitto-data` PVC, the `mosquitto-tls` Certificate, the driver's RBAC, and the NetworkPolicy. The `MQTTUser` CRD ships in the install root.

### `mosquitto/storage-class`

_Enabled when `mqtt.storage_class` is set, or on `topology: ha` with a `replicated` StorageClass._

Sets `storageClassName` on the `mosquitto-data` PVC.

### `mosquitto/gateway`

_Enabled when the internal Envoy gateway is a LoadBalancer, or a NodePort whose `gateway.internal.node_ports` maps 8883 and 8884._

Labels the `system-mqtt` namespace for the internal Gateway, and adds a ListenerSet on 8883 and 8884, a TCPRoute per port, and a NetworkPolicy for the gateway's Envoy pods.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `csi` | always | The `mosquitto-data` PVC binds to a CSI StorageClass. |
| `pki` | always | The `private` ClusterIssuer signs the server and client certificates. |
| `gateway` | `mosquitto/gateway` is enabled | The internal Gateway admits the ListenerSet. |

## See also

- [contexts/_template/facets/addon-mqtt.yaml](../../contexts/_template/facets/addon-mqtt.yaml) for the facet wiring.
- [install/mosquitto/driver.py](install/mosquitto/driver.py) for the sidecar that issues credentials and renders the password and ACL files.
- Related add-ons: [csi](../csi/), [gateway](../gateway/).
