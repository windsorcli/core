---
title: CSI
description: Persistent storage drivers and StorageClasses. AWS EBS, Azure Disk, GCP Persistent Disk, OpenEBS host-path, and Longhorn distributed.
stack_name: CSI
---

The cluster's persistent-volume layer. Five drivers ship in this add-on,
one selected per cluster.

`aws-ebs` is for EKS, `azure-disk` is for AKS and `gcp-pd` is for GKE.
Each is a StorageClass-only wrapper around the cloud's preinstalled CSI
driver, so volumes are AZ- or zone-pinned to the node that first mounts them.

Use `openebs` on local single-node clusters. It installs a Helm release
plus a hostpath provisioner that allocates from a directory on each
node. There's no replication, and volumes are tied to the node they
were created on.

`longhorn` targets HA or schedulable-controlplane clusters. It installs
a Helm release of a distributed block-storage system that replicates
each volume across multiple nodes.

The default StorageClass is always named `single`, whatever the driver.
A workload asks for `single` and gets the provisioner that cluster
wired. Longhorn clusters also expose a `replicated` class for
explicit multi-replica volumes.

The OpenEBS, Mayastor, and Longhorn drivers also expose a `local`
class. It allocates a directory on the node the pod lands on through
the OpenEBS hostpath provisioner, so volumes are unreplicated and tied
to that node. `local_storage: false` on a worker pool or node removes
the node from the classes' candidate set (see
[Opting nodes out of `local`](#opting-nodes-out-of-local)).

## Recipes

### EKS

```mermaid
flowchart LR
  subgraph systemcsi[system-csi]
    sc[StorageClass 'single'<br/>ebs.csi.aws.com]
  end

  pvc[PersistentVolumeClaim] --> sc
  sc -.provisions.-> ebs[(EBS volume<br/>preinstalled EKS CSI driver)]
```

```yaml
flux:
  - name: csi
    dependsOn: [policy-resources, cni]
    install:
      components: [aws-ebs]
      timeout: 5m
      substitutions:
        single_storage_type: gp3
```

A StorageClass-only layer over the EBS CSI driver EKS preinstalls.
Volumes are AZ-pinned to the node that first mounts them.

### AKS

```mermaid
flowchart LR
  subgraph systemcsi[system-csi]
    sc[StorageClass 'single'<br/>disk.csi.azure.com]
  end

  pvc[PersistentVolumeClaim] --> sc
  sc -.provisions.-> disk[(Azure Disk<br/>preinstalled AKS CSI driver)]
```

```yaml
flux:
  - name: csi
    dependsOn: [policy-resources, cni]
    install:
      components: [azure-disk]
      timeout: 5m
      substitutions:
        single_storage_type: StandardSSD_LRS
```

The same StorageClass-only wrapper over the Azure Disk CSI driver AKS
preinstalls; volumes are zone-pinned.

### GKE

```mermaid
flowchart LR
  subgraph systemcsi[system-csi]
    sc[StorageClass 'single'<br/>pd.csi.storage.gke.io]
  end

  pvc[PersistentVolumeClaim] --> sc
  sc -.provisions.-> disk[(Persistent Disk<br/>preinstalled GKE CSI driver)]
```

```yaml
flux:
  - name: csi
    dependsOn: [policy-resources]
    install:
      components: [gcp-pd]
      timeout: 5m
      substitutions:
        single_storage_type: pd-balanced
```

The same StorageClass-only wrapper over the Persistent Disk CSI driver GKE
preinstalls; volumes are zone-pinned. GKE's `standard-rwo` class remains.

### Local single-node with OpenEBS host-path

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemcsi[system-csi]
    hr[HelmRelease openebs]
    prov[openebs-localpv-provisioner]
    sc[StorageClass 'single'<br/>openebs.io/local]
  end

  pvc[PersistentVolumeClaim] --> sc
  flux ==> hr --> prov
  sc -.allocates from.-> hostpath[(node hostpath<br/>local_volume_path)]
```

```yaml
flux:
  - name: csi
    dependsOn: [policy-resources, cni]
    install:
      components: [openebs, openebs/single-node, openebs/dynamic-localpv]
      timeout: 20m
      substitutions:
        local_volume_path: /var/mnt/local
```

`local_volume_path` sets the host directory the provisioner allocates
from.

### HA cluster with Longhorn

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemcsi[system-csi]
    hr[HelmRelease longhorn]
    mgr[longhorn-manager DaemonSet<br/>+ instance-manager + csi-plugin]
    sc_single[StorageClass 'single']
    sc_repl[StorageClass 'replicated']
  end

  pvc[PersistentVolumeClaim] --> sc_single
  pvc --> sc_repl
  flux ==> hr --> mgr
  sc_single -.1 replica.-> dist[(distributed block storage)]
  sc_repl -.3 replicas.-> dist
```

```yaml
flux:
  - name: csi
    dependsOn: [policy-resources, cni]
    install:
      components: [longhorn, longhorn/ha]
      timeout: 20m
    resources:
      - dependsOn: [telemetry-install]
        components: [longhorn/prometheus]
```

`longhorn/prometheus` adds a ServiceMonitor for Longhorn's own metrics,
gated on `telemetry-install`.


### Opting nodes out of `local`

Every schedulable Talos node carries the label
`windsorcli.dev/local-storage: "true"` and mounts `storage.local_base_path`
(default `/var/mnt/local`). A disk with a `selector` named `local` in a
node's `storage` list mounts at `/var/mnt/local` through the same path.

Setting `local_storage: false` on a worker pool, or on a node, removes
the label and the mount for that node. When any pool or node opts out,
the composition adds an `allowedTopologies` term matching the label to
the hostpath classes: `local` and `single` on `openebs`, `local` on
`mayastor` and `longhorn`. With no opt-out the classes are unchanged.

A StorageClass's `allowedTopologies` is immutable. The `csi` Kustomization
sets `force: true` while an opt-out exists, so Flux recreates the
classes when the term is added or removed. Existing PersistentVolumes
keep their binding.

On Mayastor with an opt-out, the etcd claims use an unscoped `etcd`
class so they schedule on any node. Adding or removing the opt-out on a
running cluster changes the etcd StatefulSet's claim class, which
Kubernetes does not allow in place; delete the StatefulSet with
`--cascade=orphan` before the change.

Node-level `local_storage: false` takes effect on platforms where
Windsor builds a per-node machine patch. Elsewhere only the pool-level
value is honored.

### Quota

`local_volume_quota` makes the hostpath classes set `XFSQuota`, which needs
the volume at `storage.local_base_path` mounted with `prjquota`.
On Talos, `machine.features.diskQuotaSupport` covers the EPHEMERAL
partition and `projectQuotaSupport` in a user volume's `filesystem` covers
a `local` disk. Neither default is documented upstream. Where the mount
lacks `prjquota`, set `storage.quota: false`; the classes then
skip quota enforcement and a PVC can use more than its requested size.

## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `single_storage_type` | `aws-ebs`, `azure-disk` or `gcp-pd` is enabled | Disk type for the cloud `single` StorageClass. Sourced from `storage.single_storage_type`. AWS values: `gp3` (default), `gp2`, `io1`. Azure values: `StandardSSD_LRS` (default), `Premium_LRS`, `UltraSSD_LRS`. GCP values: `pd-balanced` (default), `pd-ssd`, `pd-standard`. |
| `local_volume_quota` | `longhorn/local` or `openebs/dynamic-localpv` is enabled | Whether the hostpath classes set `XFSQuota` to enforce each PVC's requested size. Sourced from `storage.quota`. |
| `local_volume_path` | `longhorn/local` or `openebs/dynamic-localpv` is enabled | Host directory the OpenEBS hostpath provisioner allocates from. Sourced from `storage.local_base_path` (default `/var/mnt/local`). The directory must exist on every node before any PVC is created. |

## Components

### `aws-ebs`

_Enabled when platform is AWS (EKS)._

StorageClass `single` (default class) using `ebs.csi.aws.com`, `WaitForFirstConsumer`, `allowVolumeExpansion: true`, `encrypted: true`, `fsType: ext4`, `type: ${single_storage_type}`. The CSI driver itself is preinstalled by EKS; this component ships StorageClass only.

### `azure-disk`

_Enabled when platform is Azure (AKS)._

StorageClass `single` (default class) using `disk.csi.azure.com`, `WaitForFirstConsumer`, `allowVolumeExpansion: true`, `cachingMode: ReadWrite`, `fsType: ext4`, `skuName: ${single_storage_type}`. The CSI driver itself is preinstalled by AKS.

### `gcp-pd`

_Enabled when platform is GCP (GKE)._

StorageClass `single` (default class) using `pd.csi.storage.gke.io`, `WaitForFirstConsumer`, `allowVolumeExpansion: true`, `fsType: ext4`, `type: ${single_storage_type}`. The CSI driver itself is preinstalled by GKE.

### `openebs`

_Enabled when `storage.driver: openebs`._

Helm release of the `openebs` chart in `system-csi`. The hostpath `localpv-provisioner` is enabled at this layer; the variant components below tune it. zfs-localpv, lvm-localpv, and mayastor sub-charts are disabled.

| Variant | Enabled when | Effect |
|---|---|---|
| `single-node` | openebs driver AND single-node topology | Patches the openebs HelmRelease to set `localpv-provisioner.localpv.enableLeaderElection: false`. Avoids Lease churn on single-node clusters. |
| `dynamic-localpv` | openebs driver | Enables the openebs localpv-provisioner and creates two StorageClasses (`local`, and `single` as default class). Both use `openebs.io/local` hostpath, `BasePath: ${local_volume_path}`, `WaitForFirstConsumer`. |
| `mayastor` | mayastor driver | Enables the Mayastor sub-chart. The chart's `openebs-io-engine` DaemonSet uses `updateStrategy: OnDelete`, so the HelmRelease sets `healthCheckExprs` that skip the updated-pod count for OnDelete DaemonSets and keep kstatus's other DaemonSet checks. The `openebs/mayastor/io-engine-roll` resources component runs `roll.sh` from a CronJob every 30 minutes. The script replaces one outdated io-engine pod at a time, and only on a node that holds no target or replica of a degraded volume. Before each replacement it cordons the storage node and drains its volume targets, then checks the volumes again. A drain needs NVMe ANA on every frontend. While an HA node agent is not Ready, the script replaces no pod on any node, except one whose storage node is not Online. The script skips a node whose restart takes a volume offline (see below). A pod that is not Ready gets the same checks unless its storage node is not Online, but it does not wait for a degraded volume that has no target and no online replica on its node. It talks to the Mayastor REST API through the apiserver service proxy, so it does not depend on the chart version. RBAC cannot limit a service proxy to paths, so the job's Role reaches the whole REST API; any pod in the cluster can already reach that API on port 8081 without authentication. Flux reports the HelmRelease Ready before the io-engine pods update, and the roll starts at the next scheduled run. A run that cannot finish stops after 55 minutes, logs what it was waiting for and fails, and the next run resumes from the current state. There is no maintenance window. |
| `mayastor/arm64` | mayastor driver AND arm64 storage nodes | Patches the HelmRelease for the `develop` images that arm64 nodes run: mounts `/var/lib/kubelet` read-only in the io-engine, and connects the io-engine and the HA node agent to agent-core over `http://`. Renovate leaves the `develop` digests alone, so update them by hand. |

To give a DiskPool topology labels, list them in `values.yaml` under the pool's `<name>` in `pool-<node>-<name>`. The `<name>` is a disk name, or `<node>-<index>` for a metal worker's `storage_devices`, counted from 0:

```yaml
storage:
  driver: mayastor
  disk_pool_labels:
    data: # pool-<node>-data on every worker with a data disk
      example.com/pool: bulk
    minisforum-1-0: # pool-minisforum-1-minisforum-1-0
      example.com/pool: fast
```

A StorageClass selects pools by these labels with `poolAffinityTopologyLabel`. A key that matches no pool is ignored.

Mayastor reads the labels only when it creates a pool, so adding, changing or removing one in `values.yaml` has no effect on an existing pool. Set the label on an existing pool through the REST API as well, and write any `/` in the key as `%2F`:

```bash
kubectl -n system-csi port-forward svc/openebs-api-rest 8081
curl -X PUT "http://localhost:8081/v0/pools/pool-<node>-<name>/label/example.com%2Fpool=bulk?overwrite=true"
```

To remove a label, send `DELETE` to `/v0/pools/pool-<node>-<name>/label/example.com%2Fpool`. Do not delete the DiskPool to apply a label, because deleting it destroys the pool and its data.

With `storage.driver: mayastor`, drain a node when you reboot it:

```bash
talosctl reboot --drain -n <node>
```

The `openebs-io-engine`, `openebs-csi-node` and `openebs-agent-ha-node` pods run at `system-node-critical`. On shutdown, each node's kubelet gives ordinary pods 60s to stop and unmount their volumes, then gives critical pods 30s. Talos does not drain on reboot unless you pass `--drain`, and a pod that overruns the 60s can leave its Mayastor volume mounted after the io-engine stops, which can hang the reboot.

The `io-engine-roll` job skips a node in two cases, because the restart would take a volume offline:

- The node holds the only replica of a volume. Every volume of the `single` class has one replica, so this is the usual case.
- The node holds the target of a volume with one replica, or a target that cannot move because the HA node agent is not installed, no other storage node is Online, or a frontend node has no NVMe ANA.

A skipped node keeps its old io-engine pod, which continues to serve I/O. The job logs the node and the volume UUIDs, finishes without an error, and checks the node again at the next run:

```bash
kubectl -n system-csi logs -l batch.kubernetes.io/job-name --tail=-1 | grep skipping
```

For a dynamically provisioned volume, the PersistentVolume is `pvc-<uuid>`. To restart the io-engine on a skipped node, stop the workloads that use those volumes, then label the Kubernetes node:

```bash
kubectl label node <node> windsorcli.dev/io-engine-restart=allow
```

The next run restarts the pod, and the volumes are offline until the io-engine is back. The label stays in effect for later upgrades. To remove it:

```bash
kubectl label node <node> windsorcli.dev/io-engine-restart-
```

Flux reports Ready while nodes still run the old io-engine, so read the job's log to see why a node has not restarted:

```bash
kubectl -n system-csi logs -l batch.kubernetes.io/job-name --tail=-1
```

| Cause | What the job does | What to do |
|---|---|---|
| The restart takes a volume offline | Skips the node and completes | Stop the workloads, then label the node |
| A volume is degraded | Waits, then fails | Repair the replica or its DiskPool if the volume does not rebuild |
| An HA node agent, or an agent-core, api-rest or etcd pod, is not Ready | Waits, then fails | Fix the pod |
| A drain takes longer than 15 minutes | Removes the cordon and fails | Check that another storage node is Online |
| The new io-engine pod does not become Ready | Waits, then fails. Restarts no healthy io-engine pod | Fix the pod, or roll back the version. One-replica volumes on the node are offline until then |

With `telemetry.metrics.enabled: true`, two kube-prometheus-stack alerts cover the job. `KubeDaemonSetRolloutStuck` for `openebs-io-engine` fires while a node is skipped or the restarts make no progress. `KubeJobFailed` fires for a failed run, and continues after a later run succeeds until you delete the failed Job.

### `longhorn`

_Enabled when `storage.driver: longhorn`. Composed with the `openebs` component (hostpath provisioner only) and `longhorn/local`, a `local` StorageClass using `openebs.io/local`._

Helm release of Longhorn in `system-csi`, plus a StorageClass `single` (default class) using `driver.longhorn.io` with `numberOfReplicas: "1"`, `volumeBindingMode: Immediate`, `allowVolumeExpansion: true`.

| Variant | Enabled when | Effect |
|---|---|---|
| `single-node` | longhorn driver AND (single-node topology OR `cluster.controlplanes.schedulable: true`) | Patches the longhorn HelmRelease to add `defaultSettings.taintToleration: "node-role.kubernetes.io/control-plane:NoSchedule"` so Longhorn pods schedule on tainted control planes. |
| `ha` | longhorn driver AND ha topology | Patches the longhorn HelmRelease for HA: `defaultReplicaCount: 3`, hard `replicaSoftAntiAffinity: false`, `longhornUI.replicas: 2`, CSI sidecar replicas at 3. |
| `prometheus` | longhorn driver AND `observability.enabled: true` | ServiceMonitor for `longhorn-manager` metrics on the `manager` port. |

## Dependencies

`csi-install` includes the `openebs` HelmRelease that `longhorn` composes, so the install tier's wait covers it.

| Add-on | Required when | Reason |
|---|---|---|
| `policy-resources` | `policies.enabled: true` | `system-csi` runs at PSA `privileged`; Kyverno's image-digest and admission policies must be live before CSI driver pods are admitted. |
| `cni` | always (added by `option-cni`) | CSI's `node-driver-registrar` sees transient loopback connectivity drops during eBPF init and crash-loops without this ordering. |
| `telemetry-install` | longhorn driver AND (`telemetry.metrics.enabled: true` OR `telemetry.logs.enabled: true`) | The `longhorn/prometheus` ServiceMonitor needs Prometheus to be live. |


## See also

- [contexts/_template/facets/platform-aws.yaml](../../contexts/_template/facets/platform-aws.yaml) for the AWS EBS wiring.
- [contexts/_template/facets/platform-azure.yaml](../../contexts/_template/facets/platform-azure.yaml) for the Azure Disk wiring.
- [contexts/_template/facets/platform-gcp.yaml](../../contexts/_template/facets/platform-gcp.yaml) for the Persistent Disk wiring.
- [contexts/_template/facets/option-storage.yaml](../../contexts/_template/facets/option-storage.yaml) for OpenEBS and Longhorn driver selection.
- [contexts/_template/facets/option-single-node.yaml](../../contexts/_template/facets/option-single-node.yaml) for the single-node OpenEBS overlay.
- [contexts/_template/facets/option-cni.yaml](../../contexts/_template/facets/option-cni.yaml) where the `cni` reverse dependency is added.
- Related add-ons: [policy](../policy/), [cni](../cni/), [telemetry](../telemetry/), [observability](../observability/).
