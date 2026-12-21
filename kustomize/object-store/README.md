---
title: Object-store
description: SeaweedFS object store with an S3 API, and one bucket and S3 identity for each consumer.
---

An S3-compatible object store at `http://seaweedfs-s3.system-object-store:8333`.
Each consumer gets its own bucket and an S3 identity that can use only that
bucket. The S3 gateway rejects a request with no credentials.

The default and only driver is `seaweedfs`.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph ns[system-object-store]
    admin_job[Job seaweedfs-s3-admin]
    admin[(Secret seaweedfs-s3-admin)]
    bucket_job[Job object-store-consumer]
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
  admin_job -->|generates| admin
  s3 -->|reads| admin
  bucket_job -->|reads| admin
  bucket_job -->|writes| creds
  bucket_job -->|bucket, identity| s3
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

## Operations

### Rotate the keys of a consumer

Delete the Secret and the Job. Flux creates the Job again at its next
reconciliation, within five minutes, and the Job writes new keys and revokes the
old ones. The old keys work until then. Restart the consumer when the new Secret
exists.

```bash
windsor exec -- kubectl delete secret object-store-velero -n system-backup
windsor exec -- kubectl delete job object-store-velero -n system-object-store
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

- The master, volume server, and filer ports have no authentication, and the filer holds the S3 keys in clear text. A NetworkPolicy admits only port 8333 from other pods. A cluster whose CNI does not enforce NetworkPolicy leaves the other ports open to every pod.
- Traffic to the S3 gateway is plain HTTP. Requests are signed, and object data is not encrypted in transit.
- A consumer identity can list its bucket, and read, write, and delete its objects. It cannot create a bucket, change the bucket policy or versioning, or call the IAM API.
- The Secret `seaweedfs-s3-admin` holds an identity with full access to every bucket. Only the gateway and the consumer Jobs use it.
- The `system-object-store` namespace enforces the `restricted` Pod Security level.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `object_store_replication` | always | SeaweedFS replication code: `000` for one copy, `001` for a second copy on another volume server. From `object_store.seaweedfs.replication`. |
| `object_store_consumer` | `seaweedfs/bucket` is enabled | Name of the consumer. The Job, the identity, and the Secret take their names from it. |
| `object_store_namespace` | `seaweedfs/bucket` is enabled | Namespace that receives the consumer Secret. |
| `object_store_bucket` | `seaweedfs/bucket` is enabled | Name of the bucket. |

## Components

### `seaweedfs`

_Enabled when `object_store.enabled` is true._

Helm release of the SeaweedFS chart with one master, volume server, filer, and S3 gateway, their NetworkPolicies, and the Job that generates the admin identity. The PVCs are 1Gi for the master, 20Gi for the volume server, and 5Gi for the filer.

### `seaweedfs/ha`

_Enabled when `topology` is `ha`._

Three masters, three volume servers, two filers, and two S3 gateways, with a PodDisruptionBudget for each part.

### `seaweedfs/postgres`

_Enabled when `object_store.seaweedfs.filer_store` is `postgres`._

A CloudNativePG Cluster `seaweedfs-db` with a 5Gi volume for the filer metadata, in place of the filer PVC.

### `seaweedfs/postgres/ha`

_Enabled when `topology` is `ha` and `object_store.seaweedfs.filer_store` is `postgres`._

Three PostgreSQL instances, one per node.

### `seaweedfs/chart-registry`

_Enabled when `charts.registry` is set._

Pulls the chart from that OCI registry.

### `seaweedfs/bucket`

_Enabled by the facet of each consumer._

One bucket, one S3 identity, and the consumer Secret.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `csi` | always | The PVCs bind to the default StorageClass. |
| `database` | `seaweedfs/postgres` is enabled | CloudNativePG runs the metadata database. |

## See also

- [contexts/_template/facets/addon-object-store.yaml](../../contexts/_template/facets/addon-object-store.yaml) for the facet wiring.
- Related add-ons: [csi](../csi/), [database](../database/).
