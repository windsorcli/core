---
title: SMB
description: Samba share of an existing PVC, served on the internal gateway.
---

A Samba server that shares one existing PVC over SMB. The blueprint that owns
the PVC names it in `values.yaml`, along with a label selector for the pod that
already mounts it. A client on the LAN, such as a Mac, connects to the internal
gateway address on port 445.

Samba runs in the namespace of the PVC, because a pod can mount only a PVC from
its own namespace. Only the `system-smb` namespace, the gateway listener, and
the route live in core's namespace.

## Architecture

```mermaid
flowchart LR
  client[SMB client]

  subgraph gw[system-gateway]
    envoy[internal Gateway<br/>:445]
  end

  subgraph core[system-smb]
    lset[ListenerSet smb]
    route[TCPRoute smb]
  end

  subgraph app[smb.pvc.namespace]
    grant[ReferenceGrant]
    svc[Service samba<br/>:445]
    samba[Deployment samba<br/>:4450]
    cred[(Secret samba-credentials)]
    pvc[(PVC smb.pvc.name)]
    peer[Pod matching<br/>smb.colocate_with]
  end

  client -->|SMB| envoy
  lset --> envoy
  envoy -->|TCPRoute| route
  route -->|allowed by| grant
  route --> svc
  svc --> samba
  samba -->|reads| cred
  samba --> pvc
  peer --> pvc
```

Samba runs as `smb.uid` and `smb.gid` with a read-only root filesystem and no
capabilities. An entrypoint script writes `smb.conf` and creates the user in a
memory-backed `tdbsam` from the `samba-credentials` Secret on each start. The
share requires that user, refuses guests, and asks clients to encrypt.

## Recipes

### Share a PVC

```yaml
smb:
  enabled: true
  pvc:
    name: jellyfin-media
    namespace: jellyfin
  colocate_with:
    app.kubernetes.io/name: jellyfin
  share: media
  username: rips
  password: <secret reference>
  uid: 1000
  gid: 1000
```

The `password` takes a `secret()` reference from the context's secret store, never a literal. The PVC and its namespace MUST exist. Flux retries until they do. A client
opens `smb://<gateway.internal.ip>/media`.

### Expose the share on the LAN

The internal Envoy gateway carries port 445 when it is a LoadBalancer:

```yaml
gateway:
  internal:
    ip: 10.5.1.20
```

A NodePort internal gateway carries it when `gateway.internal.node_ports` maps
port 445. The `cilium` gateway driver does not expose the share.

### Match the owner of the files

Files written over SMB are owned by `smb.uid` and `smb.gid`, with mode `0664`
for files and `0775` for directories. The pod mounts the PVC with `fsGroup` set
to `smb.gid`, so a reader needs that uid, or that gid as its group, to open
them. For Jellyfin, set `smb.uid` and `smb.gid` to the user and `fsGroup` of
its pod. Other writers to the volume SHOULD use the same gid.

### Share a ReadWriteOnce volume

A ReadWriteOnce volume attaches to one node. `smb.colocate_with` is a label map
that becomes a required pod affinity on `kubernetes.io/hostname`, so the Samba
pod lands on the node that runs the pods carrying those labels. The blueprint
names no node.

Affinity applies when the Samba pod schedules. If the pod that holds the volume
moves to another node, Samba keeps the volume attached to the old node and the
new pod stays pending. Restart the `samba` Deployment after such a move.

An RWX layer such as NFS removes the constraint, at the cost of another server
and a second copy of the data path. The add-on does not provide one.

## Operations

- The image is amd64 only. A cluster with arm64 nodes that matches `smb.colocate_with` leaves the pod `Pending` or in `ImagePullBackOff`.
- Changing `smb.password` rewrites the Secret. Restart the `samba` Deployment to apply it.
- `fsGroupChangePolicy: OnRootMismatch` limits the ownership change to the volume root when it already matches `smb.gid`. The first start on a large existing volume can take time while the kubelet changes ownership.
- Samba logs to stdout. A refused login logs the user name and the client address.

## Security

- The `smb.password` value reaches the cluster only through the `samba-credentials` Secret, which Flux creates from the context's secrets. Nothing in the repository holds it.
- Samba accepts SMB2.1 and later, with `smb encrypt = desired`, and no guest access.
- The NetworkPolicy admits port 4450 only from the internal gateway's Envoy pods. The Service is `ClusterIP`.
- The `system-smb` namespace enforces the `restricted` Pod Security level.
- The LAN reaches the share through the internal gateway. Restrict who can reach `gateway.internal.ip` at the network edge.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `smb_namespace` | always | Namespace of the PVC, `smb.pvc.namespace`. |
| `smb_pvc_name` | always | `smb.pvc.name`. |
| `smb_share_name` | always | Share name, `smb.share`. |
| `smb_username` | always | Samba user, `smb.username`. |
| `smb_uid` | always | `smb.uid`. |
| `smb_gid` | always | `smb.gid`. |
| `smb_read_only` | always | `true` mounts the PVC read-only. |
| `smb_read_only_yn` | always | `yes` or `no`, for the share's `read only` option. |
| `smb_colocate_labels` | always | `smb.colocate_with` as a one-line JSON map. |

## Components

### `samba`

The Samba Deployment, the `samba` Service, the identity and entrypoint ConfigMaps, and a NetworkPolicy in the PVC's namespace. Also the `system-smb` namespace with its ListenerSet, TCPRoute, and a ReferenceGrant that lets the route reach the Service.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `gateway` | always | The internal Gateway admits the ListenerSet and carries port 445. |

## See also

- [contexts/_template/facets/addon-smb.yaml](../../contexts/_template/facets/addon-smb.yaml) for the facet wiring.
- Related add-ons: [mqtt](../mqtt/), [gateway](../gateway/).
