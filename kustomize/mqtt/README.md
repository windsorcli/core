---
title: MQTT
description: Mosquitto MQTT broker that applies client identities and ACLs from labeled ConfigMaps and Secrets.
---

An MQTT broker at `broker.mqtt.svc:1883`, with no TLS and no anonymous access. A
client declares its user name, password, and topic filters with a ConfigMap and a
Secret in the `mqtt` namespace, and the broker applies them without a restart.

The default and only driver is `mosquitto`. A later driver reads the same client
objects and keeps the same Service name and port.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph mqtt[mqtt]
    deploy[Deployment mosquitto]
    driver[Container driver<br/>native sidecar]
    broker[Container mosquitto]
    auth[(emptyDir auth<br/>passwd + acl)]
    pvc[(PVC mosquitto-data)]
    svc[Service broker :1883]
    objects[ConfigMap + Secret<br/>mqtt-client-name]
  end

  subgraph app[client namespace]
    client[Pod with label<br/>mqtt.windsorcli.dev/client]
  end

  flux ==> deploy
  deploy --> driver
  deploy --> broker
  driver -.watches.-> objects
  driver -->|writes| auth
  driver -.SIGHUP.-> broker
  broker -->|reads| auth
  broker --> pvc
  svc --> broker
  client -->|MQTT| svc
```

The `driver` sidecar watches the labeled ConfigMaps and Secrets, writes the
Mosquitto password file and ACL file to a memory-backed `emptyDir`, and sends
`SIGHUP` to Mosquitto when either file changes. Mosquitto starts only after the
first ACL file exists. Retained messages and persistent sessions live on the
`mosquitto-data` PVC.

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

### Declare a client

A client writes two objects named `mqtt-client-<name>` in the `mqtt` namespace,
each with the label `mqtt.windsorcli.dev/client: <name>`. Each list value holds
one topic filter per line.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: mqtt-client-tuya2mqtt
  namespace: mqtt
  labels:
    mqtt.windsorcli.dev/client: tuya2mqtt
data:
  subscribe: |
    tuya2mqtt/+/+/set
  publish: |
    tuya2mqtt/#
  export_subscribe: |
    tuya2mqtt/#
  export_publish: |
    tuya2mqtt/+/+/set
---
apiVersion: v1
kind: Secret
metadata:
  name: mqtt-client-tuya2mqtt
  namespace: mqtt
  labels:
    mqtt.windsorcli.dev/client: tuya2mqtt
stringData:
  password: change-me
```

The ConfigMap keys are below.

| Key | Content |
|---|---|
| `subscribe` | Filters the identity can read. |
| `publish` | Filters the identity can write. |
| `export_subscribe` | Filters of a bridge's own topic root that each consumer can read. |
| `export_publish` | Filters of a bridge's own topic root that each consumer can write. |
| `consumer` | `true` also gives the identity the export filters of every identity. Default `false`. |

The client pod carries the same label, which the broker's NetworkPolicy admits.

## Operations

- If a client cannot connect, look for `skip <name>: <rule>` in the `driver` container log. The driver skips an identity whose name does not match `^[a-z0-9][a-z0-9-]{0,40}$`, whose objects are misnamed or missing, whose Secret has no `password` key, or whose `consumer` value is not `true` or `false`.
- A filter that starts with `$`, consists only of `+` levels followed by a final `#`, or places a wildcard inside a level also skips the identity. The other identities stay in force.
- If the pod stays in `Init`, the driver has not reached the Kubernetes API. Its log names the failing request.
- A changed password or topic filter applies on reload. Connected clients keep their sessions.

## Security

- The `mqtt` namespace enforces the `restricted` Pod Security level. Both containers run as uid 1883 with a read-only root filesystem and no capabilities.
- The driver's Role grants `get`, `list`, and `watch` on ConfigMaps and Secrets in `mqtt` only. Only the driver mounts a service account token.
- The Role covers every Secret in `mqtt`, labeled or not. The `mqtt` namespace MUST hold only the broker and client objects.
- The password file holds PBKDF2-SHA512 hashes, mode `0600`, on a memory-backed volume.
- The NetworkPolicy admits port 1883 only from pods labeled `mqtt.windsorcli.dev/client`, in any namespace.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `mqtt_storage_class` | `mosquitto/storage-class` is enabled | StorageClass of the `mosquitto-data` PVC. |

## Components

### `mosquitto`

_Enabled when `mqtt.driver == 'mosquitto'`._

The Mosquitto Deployment with its `driver` sidecar, the `broker` Service, the `mosquitto-data` PVC, the driver's RBAC, and the NetworkPolicy.

### `mosquitto/storage-class`

_Enabled when `mqtt.storage_class` is set._

Sets `storageClassName` on the `mosquitto-data` PVC.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `csi` | always | The `mosquitto-data` PVC binds to a CSI StorageClass. |

## See also

- [contexts/_template/facets/addon-mqtt.yaml](../../contexts/_template/facets/addon-mqtt.yaml) for the facet wiring.
- [install/mosquitto/driver.py](install/mosquitto/driver.py) for the sidecar that renders the password and ACL files.
- Related add-ons: [csi](../csi/).
