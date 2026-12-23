---
title: Devices
description: Node Feature Discovery labels for USB serial devices and Intel and NVIDIA GPUs, and device plugins that expose them and optical drives as extended resources.
---

Node Feature Discovery labels each node that has a USB serial device or an Intel GPU, and device plugins advertise those devices, and optical drives, as extended resources. A pod requests a resource in `resources.limits` and selects a node by label, with no `hostPath` volume or privileged container.

## Architecture

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemdevices[system-devices]
    nfd_hr[HelmRelease node-feature-discovery]
    master[Deployment nfd-master]
    worker[DaemonSet nfd-worker]
    rule[NodeFeatureRule devices]
    gdp_hr[HelmRelease generic-device-plugin]
    gdp[DaemonSet generic-device-plugin]
    igp[DaemonSet intel-gpu-plugin]
  end

  node[Node labels<br/>feature.node.kubernetes.io/*]
  kubelet[kubelet device plugin API]
  pod[Workload pod<br/>limits a device resource]

  flux ==> nfd_hr --> master & worker
  flux ==> gdp_hr --> gdp
  flux ==> igp
  worker -.features.-> master
  rule -.matched by.-> master
  master --> node
  gdp & igp --> kubelet
  pod -.scheduled by label and resource.-> kubelet
```

nfd-worker reports each node's PCI devices and loaded kernel modules, and nfd-master turns the `devices` NodeFeatureRule into labels. generic-device-plugin matches serial device files by glob and registers them with the kubelet under the `devices.windsorcli.dev` domain. intel-gpu-plugin registers each Intel GPU as `gpu.intel.com/i915` or `gpu.intel.com/xe`, by the kernel driver that bound it. A GPU gets a label only when its Talos extension has loaded the kernel driver.

generic-device-plugin also registers each `devices.optical` entry. The kubelet advertises the resource only on a node whose `/dev/disk/by-id/` has a match, so the scheduler places a pod that requests it on that node. The DaemonSet tolerates every `NoSchedule` and `NoExecute` taint, and its image has an arm64 build.

## Recipes

### Serial devices only

```yaml
flux:
  - name: devices
    install:
      components:
        - node-feature-discovery
        - generic-device-plugin
    resources:
      - components:
          - node-feature-rules
```

### Optical drive

```yaml
devices:
  enabled: true
  optical:
    ripper:
      block: ["usb-HL-DT-ST_DVD-ROM_*"]
```

To pass the drive's SCSI generic node, add `generic: /dev/sgN`. Read N from `ls /sys/class/block/sr0/device/scsi_generic` on the node first. A wrong `generic` gives the pod raw SCSI access to another disk, because `/dev/sg0` is usually the node's first SATA, SAS, or SCSI disk.

A pod requests `devices.windsorcli.dev/ripper: 1` in `resources.limits` and gets the drive at `/dev/sr0`, and at `/dev/sg0` when `generic` is set. A SATA drive matches with a glob such as `ata-*DVD*`. List a node's names with `ls /dev/disk/by-id/`. A pod on a node that has the `node-role.kubernetes.io/edge:NoSchedule` taint still needs a matching toleration.

### Intel GPU

```yaml
flux:
  - name: devices
    install:
      components:
        - node-feature-discovery
        - intel-gpu-plugin
    resources:
      - components:
          - node-feature-rules
```

### NVIDIA GPU

```yaml
flux:
  - name: devices
    install:
      components:
        - node-feature-discovery
        - gpu-operator
    resources:
      - components:
          - node-feature-rules
```

A pod requests `nvidia.com/gpu` and sets `runtimeClassName: nvidia`.

## Operations

- If a USB serial device gets no resource, list `/dev/serial/by-id/` on the node and check that a glob in its `devices.serial` entry matches the name.
- If an optical drive gets no resource, list `/dev/disk/by-id/` on the node and check that a glob in its `devices.optical` entry matches the name.
- If a pod sees the wrong `/dev/sg0`, set `generic` to the node that belongs to the drive. SCSI generic numbers shift when other SCSI or USB storage is attached.
- If a GPU node has no `gpu-intel` label, check that the i915 or xe Talos extension is installed and its module is loaded.
- If a GPU node does not advertise `nvidia.com/gpu`, check the `nvidia-operator-validator` pod in `system-devices` on that node.
- If a pod waits on `gpu.intel.com/i915`, check whether the node advertises `gpu.intel.com/xe` instead. Lunar Lake, Battlemage, and newer GPUs bind xe.
- If a non-root pod cannot open its device, check that the node carries the containerd `device_ownership_from_security_context` patch.
- The `usb-serial` label stays after the dongle is unplugged, until the node reboots.

## Security

- `system-devices` runs at the `privileged` Pod Security level, because nfd-worker, the device plugins, and the GPU Operator mount host paths and generic-device-plugin runs privileged.
- A pod that requests a device resource passes the `baseline` level. The plugin mounts the device node, so the pod needs no extra capability.
- Neither the generic nor the Intel device plugin mounts a service account token.

## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `generic_device_plugin_devices` | `generic-device-plugin` is enabled | JSON list of `--device` specs, one per `devices.serial` and `devices.optical` name with its globs. |

## Components

### `node-feature-discovery`

_Enabled when `devices.enabled: true`._

Helm release of Node Feature Discovery with nfd-master, nfd-worker on every node, and nfd-gc. The topology updater is off. The `NodeFeatureRule` CRD comes from the `crds:` layer, so the release skips the chart's CRDs.

### `generic-device-plugin`

_Enabled when `devices.enabled: true` and `devices.serial` or `devices.optical` has an entry._

Helm release of generic-device-plugin with `--domain devices.windsorcli.dev`. It exposes each `devices.serial` name at `/dev/<name>`, and each `devices.optical` name's block device at `/dev/sr0` and its `generic` node at `/dev/sg0`. A pod that requests several optical resources, or one resource more than once, gets conflicting mounts.

### `intel-gpu-plugin`

_Enabled when a node's effective `devices.gpu.drivers` has `intel`._

Intel's GPU device plugin DaemonSet, vendored from its upstream deployment, with `-shared-dev-num=10` on nodes labeled `feature.node.kubernetes.io/gpu-intel`. A pod gets the card and render nodes under `/dev/dri/`.

### `gpu-operator`

_Enabled when a node's effective `devices.gpu.drivers` has `nvidia`._

NVIDIA's GPU Operator with the driver, container toolkit, NFD, and MIG manager disabled, because the Talos extensions and the `node-feature-discovery` component supply them. It runs the device plugin, GPU Feature Discovery, the DCGM exporter, and the validator on nodes with an NVIDIA PCI device, and creates the `nvidia` RuntimeClass. A pod gets `nvidia.com/gpu`, and GPU Feature Discovery labels the node with `nvidia.com/gpu.product`, `nvidia.com/gpu.count`, and `nvidia.com/gpu.memory`.

### `node-feature-rules`

_Enabled when `devices.enabled: true`._

The `devices` NodeFeatureRule. It sets `feature.node.kubernetes.io/usb-serial`, `gpu-intel`, `video-encode`, and `video-decode` to `"true"`.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `crds` | always | Supplies the `NodeFeatureRule` and `NodeFeature` CRDs before the resources tier applies. |

## See also

- [contexts/_template/facets/addon-devices.yaml](../../contexts/_template/facets/addon-devices.yaml) for the wiring and `requires:` rules.
- [contexts/_template/facets/config-talos.yaml](../../contexts/_template/facets/config-talos.yaml) for the GPU extensions and machine config patches.
- [terraform/cluster/talos/extensions](../../terraform/cluster/talos/extensions/) for the extension installer.
