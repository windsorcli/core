---
title: Object-store
description: SeaweedFS object store with an S3 API, one bucket and S3 identity for each consumer, and static clients for site buckets.
---

An S3-compatible object store at `http://seaweedfs-s3.system-object-store:8333`.
Each consumer gets its own bucket and an S3 identity that can use only that
bucket. Site buckets and static clients in `values.yaml` serve tools outside
the cluster, such as a NAS backup job. The S3 gateway rejects a request with no
credentials.

The default and only driver is `seaweedfs`.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph ns[system-object-store]
    admin_job[Job seaweedfs-s3-admin]
    admin[(Secret seaweedfs-s3-admin)]
    bucket_job[Job object-store-consumer]
    clients_job[Job object-store-clients]
    client_creds[(Secret object-store-client-name)]
    s3[S3 gateway<br/>:8333]
    filer[Filer]
    master[Master]
    volume[Volume server]
    meta[(PVC or PostgreSQL<br/>object metadata)]
    data[(PVC<br/>object data)]
  end

  subgraph app[consumer namespace]
    creds[(Secret object-store-consumer)]
    client[Pod]
  end

  flux ==> admin_job
  flux ==> bucket_job
  flux ==> clients_job
  admin_job -->|generates| admin
  s3 -->|reads| admin
  bucket_job -->|reads| admin
  bucket_job -->|writes| creds
  bucket_job -->|bucket, identity| s3
  clients_job -->|reads| admin
  clients_job -->|writes| client_creds
  clients_job -->|buckets, identities| s3
  client -->|reads| creds
  client -->|S3| s3
  s3 --> filer
  s3 --> volume
  filer --> master
  filer --> meta
  volume --> master
  volume --> data
```

The master assigns volumes, the volume servers hold object data, and the filer
maps bucket and object names to that data. The S3 identities are files in the
filer.

## Recipes

### Enable the store

```yaml
object_store:
  enabled: true
```

One pod runs for each of the four parts, with one copy of each object. The
filer keeps object metadata in a LevelDB database on its own PVC.

### Run the store with high availability

```yaml
topology: ha
object_store:
  enabled: true
  seaweedfs:
    filer_store: postgres
```

This runs three masters, three volume servers, two filers, and two S3 gateways,
and keeps two copies of each object on different volume servers. The masters,
the volume servers, and the PostgreSQL instances each need three nodes. The
`postgres` filer store turns on the in-cluster PostgreSQL operator, and
`topology: ha` requires it because two filers cannot share a LevelDB database.

Choose `filer_store` before the first install. The add-on does not move object
metadata between stores, so a later change leaves every bucket empty and its
data unreachable.

### Set the size and the StorageClass

```yaml
object_store:
  enabled: true
  seaweedfs:
    storage_size: 100Gi
    storage_class: replicated
```

`storage_size` is the size of the PVC that holds object data. The default is
20Gi and the minimum is 10Gi. With `topology: ha` each of the three volume
servers has a PVC of that size and each object has two copies, so 20Gi stores
about 30Gi of objects.

SeaweedFS keeps objects in volumes of 1 GB and never puts two buckets in one
volume. Each bucket takes at least one volume, and the filer's log takes up to
four. A 10Gi PVC therefore has room for six buckets with one copy of each
object.

The volume server takes its limit from the free space of the filesystem that
backs the PVC. On a hostpath class with `storage.quota` off, that is
the whole disk of the node, and `storage_size` does not limit the store.

`storage_class` applies to every PVC of the store, and to the PostgreSQL volume
with the `postgres` filer store. Set it before the first install, because
Kubernetes cannot change the class of a PVC.

### Add a consumer

The facet of the consumer adds a `resources` entry to the `object-store` system:

```yaml
flux:
  - name: object-store
    resources:
      - name: velero
        components:
          - seaweedfs/bucket
        substitutions:
          object_store_consumer: velero
          object_store_namespace: system-backup
          object_store_bucket: <prefix>-velero
        timeout: 5m
        interval: 5m
```

Build the bucket name from `object_store_effective.prefix` in a facet
expression. The consumer, the namespace, and the bucket are all required.

The Job `object-store-velero` creates the bucket and the identity, and writes
the Secret `object-store-velero` in `system-backup` with the keys
`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`. When that Secret exists before
the Job runs, the Job registers its keys and generates none. The consumer
namespace MUST exist first; the Job fails and Flux applies it again until it
does.

Clients MUST use path-style addressing. Take the endpoint and the region from
`object_store_effective`.

### Serve the S3 API outside the cluster

```yaml
gateway:
  enabled: true
object_store:
  enabled: true
  route: internal
```

`route: internal` serves the S3 API at `s3.<dns.private_domain>` on the
internal Gateway, and `route: external` serves it at `s3.<dns.public_domain>`
on the external Gateway. The route listens only on the HTTPS listener of that
Gateway, and sets no request timeout, so a long upload or download runs to the
end. Without `route`, the store has no route.

Clients MUST use path-style addressing, as in
`https://s3.example.com/<bucket>/<key>`, and MUST trust the CA that signed the
certificate of the Gateway.

### Add site buckets and clients

```yaml
object_store:
  enabled: true
  route: internal
  buckets:
    - name: nas
  clients:
    - name: nas-backup
      buckets:
        - name: nas
          access: write
    - name: nas-audit
      buckets:
        - name: nas
          access: read
```

Each bucket is `<prefix>-site-<name>`, so with the default prefix the bucket
above is `windsor-<context id>-site-nas`. The `site-` part keeps a site bucket
apart from the bucket of a consumer with the same name. The Job `object-store-clients` creates the
buckets, an S3 identity for each client, and the Secret
`object-store-client-<name>` in `system-object-store`. A `read` grant lists and
gets objects, and a `write` grant also puts and deletes them. Each grant MUST
name an entry of `buckets`.

The Secret holds `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and
`AWS_ENDPOINT_URL`. The endpoint is `https://s3.<domain>` when `route` is set,
and the in-cluster address otherwise. This command prints the three values as
`KEY=value` lines:

```bash
windsor exec -- kubectl get secret object-store-client-nas-backup -n system-object-store \
  -o go-template='{{range $k, $v := .data}}{{$k}}={{$v | base64decode}}{{"\n"}}{{end}}'
```

With the three values exported, rclone reads its remote from the environment:

```bash
export RCLONE_CONFIG_STORE_TYPE=s3
export RCLONE_CONFIG_STORE_PROVIDER=SeaweedFS
export RCLONE_CONFIG_STORE_ENV_AUTH=true
export RCLONE_CONFIG_STORE_ENDPOINT="$AWS_ENDPOINT_URL"
export RCLONE_CONFIG_STORE_FORCE_PATH_STYLE=true
rclone copy /srv/data store:windsor-local-site-nas/data
```

restic takes the endpoint and the bucket in the repository URL, and its
password from `RESTIC_PASSWORD`:

```bash
restic -o s3.bucket-lookup=path -r "s3:$AWS_ENDPOINT_URL/windsor-local-site-nas/restic" init
restic -o s3.bucket-lookup=path -r "s3:$AWS_ENDPOINT_URL/windsor-local-site-nas/restic" backup /srv/data
```

A client with only `read` access lists the snapshots with
`restic snapshots --no-lock`, because restic writes a lock file otherwise.

## Operations

### Grow the object data volume

Increase `object_store.seaweedfs.storage_size`. A Job of the Helm release
deletes the volume server StatefulSet without its pods, sets the new size on the
PVCs, and Helm creates the StatefulSet again. The StorageClass MUST have
`allowVolumeExpansion: true`:

```bash
windsor exec -- kubectl get storageclass
```

On a class without expansion the Job fails, the HelmRelease reports the failure,
and the volume server pod keeps running at the old size without a StatefulSet.
Set `storage_size` back to the old value to recover. Flux applies it after its
current health check ends, which can take 10 minutes.

A PVC cannot shrink. A smaller `storage_size` leaves the PVCs at their size.

### Respond to a full store

With `telemetry.metrics.enabled`, Prometheus alerts on the free volumes of the
volume servers: `ObjectStoreSpaceLow` when less than 20% are left, and
`ObjectStoreFull` when none is left. A write that needs a new volume then fails
with status 500, even when other buckets have unused space in their volumes.
Increase `storage_size`, or delete objects.

### Rotate the keys of a consumer

Delete the Secret and the Job. Flux creates the Job again at its next
reconciliation, within five minutes, and the Job writes new keys and revokes the
old ones. The old keys work until then. Restart the consumer when the new Secret
exists.

```bash
windsor exec -- kubectl delete secret object-store-velero -n system-backup
windsor exec -- kubectl delete job object-store-velero -n system-object-store
```

### Rotate the keys of a client

Delete the Secret of the client and the Job `object-store-clients`. Flux
creates the Job again at its next reconciliation, within five minutes, and the
Job writes new keys and deletes the old ones. The other clients keep their
keys.

```bash
windsor exec -- kubectl delete secret/object-store-client-nas-backup job/object-store-clients -n system-object-store
```

### Rotate the admin keys

The gateway reads the admin keys at startup.

```bash
windsor exec -- kubectl delete secret/seaweedfs-s3-admin job/seaweedfs-s3-admin -n system-object-store
```

After Flux creates the Secret again, restart the gateway:

```bash
windsor exec -- kubectl rollout restart deployment/seaweedfs-s3 -n system-object-store
```

### Remove a consumer

Removing the `resources` entry deletes the Job and its RBAC. The bucket, its
objects, the identity, and the consumer Secret stay.

### Remove a client or a site bucket

Removing an entry from `object_store.clients` deletes the identity and the
Secret of that client, and a request with its keys then fails with status 403.
Removing an entry from `object_store.buckets` leaves the bucket and its
objects.

### Remove the store

Setting `object_store.enabled` to `false` and running `windsor upgrade` deletes
the `system-object-store` namespace with its PVCs, so every object is lost. Copy
the objects you need to another store first.

### Resource use

Measured on arm64 with the single-node install and the `leveldb` filer store. No
amd64 measurement exists.

| Part | Idle memory | Idle CPU | Peak memory under load | CPU time under load | Memory request | Memory limit |
|---|---|---|---|---|---|---|
| Master | 28 MiB | 1m | 45 MiB | 0.5 s | 64Mi | 256Mi |
| Volume server | 26 MiB | 1m | 1024 MiB | 6.4 s | 128Mi | 1Gi |
| Filer | 27 MiB | 2m | 347 MiB | 2.6 s | 128Mi | 512Mi |
| S3 gateway | 28 MiB | 1m | 875 MiB | 9.8 s | 128Mi | 1Gi |

Peak memory is the highest cgroup value while clients wrote and read 64 objects
of 64 MiB, 32 at a time, and 20,000 objects of 64 KiB, 64 at a time. About
930 MiB of the volume server peak was page cache. CPU time is the total for a
13-second run that wrote and read 16 objects of 64 MiB and 5,000 objects of
64 KiB, 16 at a time.

The S3 gateway and the volume server each hold at most 128 MiB of uploads in
memory, and further uploads wait. The `postgres` filer store adds one PostgreSQL
instance with a request of 256Mi and a limit of 512Mi.

## Security

- The master, volume server, and filer ports have no authentication, and the filer holds the S3 keys in clear text. NetworkPolicies admit port 8333 from every pod, and the metrics port 9327 from `system-telemetry` when `telemetry.metrics.enabled` is true. A cluster whose CNI does not enforce NetworkPolicy leaves the other ports open to every pod.
- Traffic to the S3 gateway is plain HTTP inside the cluster. Requests are signed, and object data is not encrypted in transit. With `object_store.route`, the Gateway terminates TLS for requests from outside the cluster.
- A consumer identity can list its bucket, and read, write, and delete its objects. It cannot create a bucket, change the bucket policy or versioning, or call the IAM API.
- A client identity can use only the buckets its `object_store.clients` entry grants, and cannot create a bucket or call the IAM API.
- The Secret `seaweedfs-s3-admin` holds an identity with full access to every bucket. Only the gateway, the consumer Jobs, and the Job `object-store-clients` use it.
- The Job `object-store-clients` can get, list, create, patch, and delete Secrets in `system-object-store`, and nothing else in the Kubernetes API.
- The `system-object-store` namespace enforces the `restricted` Pod Security level.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `object_store_replication` | always | SeaweedFS replication code: `000` for one copy, `001` for a second copy on another volume server. From `object_store.seaweedfs.replication`. |
| `object_store_volume_size` | always | Size of each object data PVC. From `object_store.seaweedfs.storage_size`. |
| `object_store_storage_class` | always | StorageClass of the PVCs, or an empty string for the default class. From `object_store.seaweedfs.storage_class`. |
| `object_store_consumer` | `seaweedfs/bucket` is enabled | Name of the consumer. The Job, the identity, and the Secret take their names from it. |
| `object_store_namespace` | `seaweedfs/bucket` is enabled | Namespace that receives the consumer Secret. |
| `object_store_bucket` | `seaweedfs/bucket` is enabled | Name of the bucket. |
| `object_store_prefix` | `seaweedfs/clients` is enabled | Prefix of each site bucket name. From `object_store.prefix`. |
| `object_store_buckets` | `seaweedfs/clients` is enabled | `object_store.buckets` as JSON. |
| `object_store_clients` | `seaweedfs/clients` is enabled | `object_store.clients` as JSON. |
| `object_store_client_endpoint` | `seaweedfs/clients` is enabled | S3 endpoint written to each client Secret. |
| `object_store_route_gateway` | `seaweedfs/route` is enabled | Gateway in `system-gateway` that serves the route. From `object_store.route`. |
| `object_store_route_domain` | `seaweedfs/route` is enabled | Domain of that Gateway. The route serves `s3.<domain>`. |

## Components

### `seaweedfs`

_Enabled when `object_store.enabled` is true._

Helm release of the SeaweedFS chart with one master, volume server, filer, and S3 gateway, their NetworkPolicies, and the Job that generates the admin identity. The PVCs are 1Gi for the master, `object_store_volume_size` for the volume server, and 5Gi for the filer.

### `seaweedfs/ha`

_Enabled when `topology` is `ha`._

Three masters, three volume servers, two filers, and two S3 gateways, with a PodDisruptionBudget for each part.

### `seaweedfs/postgres`

_Enabled when `object_store.seaweedfs.filer_store` is `postgres`._

A CloudNativePG Cluster `seaweedfs-db` with a 5Gi volume for the filer metadata, in place of the filer PVC.

### `seaweedfs/postgres/ha`

_Enabled when `topology` is `ha` and `object_store.seaweedfs.filer_store` is `postgres`._

Three PostgreSQL instances, one per node.

### `seaweedfs/postgres/storage-class`

_Enabled when `object_store.seaweedfs.storage_class` is set and `object_store.seaweedfs.filer_store` is `postgres`._

Sets the StorageClass of the PostgreSQL volumes.

### `seaweedfs/prometheus`

_Enabled when `telemetry.metrics.enabled` is true._

PodMonitor for the volume server, filer, and S3 gateway, and a NetworkPolicy that admits scrapes from `system-telemetry`.

### `seaweedfs/chart-registry`

_Enabled when `charts.registry` is set, or is unset and the `*` entry in `registries` has an `endpoint`._

Pulls the chart from that OCI registry.

### `seaweedfs/bucket`

_Enabled by the facet of each consumer._

One bucket, one S3 identity, and the consumer Secret.

### `seaweedfs/clients`

_Enabled when `object_store.enabled` is true._

The Job `object-store-clients` and its RBAC. The Job creates the site buckets, an S3 identity and a Secret for each client, and deletes the identities and Secrets of removed clients.

### `seaweedfs/route`

_Enabled when `object_store.route` is set and `gateway.enabled` is true._

HTTPRoute `seaweedfs-s3` from `s3.<domain>` on the HTTPS listener of the Gateway to the S3 gateway, with no request timeout.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `csi` | always | The PVCs bind to `object_store.seaweedfs.storage_class`, or to the default StorageClass. |
| `database` | `seaweedfs/postgres` is enabled | CloudNativePG runs the metadata database. |
| `telemetry` | `seaweedfs/prometheus` is enabled | Prometheus scrapes the PodMonitor and evaluates the alerts. |
| `gateway` | `seaweedfs/route` is enabled | The internal or external Gateway serves the HTTPRoute. |

## See also

- [contexts/_template/facets/addon-object-store.yaml](../../contexts/_template/facets/addon-object-store.yaml) for the facet wiring.
- Related add-ons: [csi](../csi/), [database](../database/), [gateway](../gateway/), [telemetry](../telemetry/).
