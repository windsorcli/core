---
title: Virtualization
description: KubeVirt and the Containerized Data Importer, which run virtual machines on the cluster and import their disk images into volumes.
---

KubeVirt runs each virtual machine inside a pod, so a VM is scheduled, networked, and given storage like other workloads. The Containerized Data Importer (CDI) fills a PersistentVolumeClaim with a disk image from a URL, a registry, an upload, or another claim.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph systemvirtualization[system-virtualization]
    virtop[Deployment virt-operator]
    kv[KubeVirt kubevirt]
    api[Deployment virt-api]
    ctrl[Deployment virt-controller]
    handler[DaemonSet virt-handler]
    cdiop[Deployment cdi-operator]
    cdi[CDI cdi]
    cdiwork[Deployments cdi-apiserver,<br/>cdi-deployment, cdi-uploadproxy]
  end

  vm[VirtualMachine<br/>in a workload namespace]
  launcher[Pod virt-launcher]
  dv[DataVolume]
  pvc[PersistentVolumeClaim<br/>default StorageClass]

  flux ==> virtop & kv & cdiop & cdi
  kv -.read by.-> virtop
  cdi -.read by.-> cdiop
  virtop --> api & ctrl & handler
  cdiop --> cdiwork
  vm -.watched by.-> ctrl
  ctrl --> launcher
  handler -.starts the guest in.-> launcher
  dv -.watched by.-> cdiwork
  cdiwork --> pvc
  launcher --> pvc
```

Flux applies the two operators first and the `KubeVirt` and `CDI` resources after them, and each operator deploys its workloads from its resource. The resources Kustomization is ready once both report `Available`. When you create a VirtualMachine, virt-controller creates a virt-launcher pod for it, and virt-handler on that node starts the guest.

## Recipes

### Without CDI

```yaml
flux:
  - name: virtualization
    install:
      components:
        - kubevirt
    resources:
      - components:
          - kubevirt
```

### Software emulation, for amd64 nodes without KVM

```yaml
flux:
  - name: virtualization
    install:
      components:
        - kubevirt
        - cdi
    resources:
      - components:
          - kubevirt
          - kubevirt/emulation
          - cdi
```

### PCI passthrough

```yaml
flux:
  - name: virtualization
    install:
      components:
        - kubevirt
        - cdi
    resources:
      - components:
          - kubevirt
          - kubevirt/host-devices
          - cdi
        substitutions:
          kubevirt_pci_host_devices: '[{"pciVendorSelector": "10de:2571", "resourceName": "nvidia.com/GA106_RTX_A2000_12GB", "externalResourceProvider": false}]'
```

### Device handoff between workloads and VMs

```yaml
flux:
  - name: virtualization
    install:
      components:
        - kubevirt
        - cdi
    resources:
      - components:
          - kubevirt
          - kubevirt/host-devices
          - kubevirt/device-handoff
          - cdi
        substitutions:
          kubevirt_pci_host_devices: '[{"pciVendorSelector": "10de:2571", "resourceName": "nvidia.com/GA106_RTX_A2000_12GB", "externalResourceProvider": false}]'
          kubevirt_device_handoff_drain_timeout: 5m
```

### Virtual machines

```yaml
flux:
  - name: virtualization
    install:
      components:
        - kubevirt
        - cdi
    resources:
      - components:
          - kubevirt
          - kubevirt/vms
          - cdi
        substitutions:
          kubevirt_vms: '[{"name": "demo", "namespace": "vms", "node": "worker-1", "cores": 2, "dedicated": false, "memory": "4Gi", "hugepages": "", "preference": "", "diskSize": "20Gi", "storageClass": "", "diskSource": {}, "runStrategy": "Always", "bootKey": false, "cdromBus": "", "cdroms": [], "hostDevices": [], "ports": [], "serviceAnnotations": {}, "sysprepSecret": ""}]'
```

## Operations

- If a VM waits with `Insufficient devices.kubevirt.io/kvm`, the node has no `/dev/kvm`. Enable virtualization in the firmware or nested virtualization in the hypervisor. On amd64 nodes you can set `virtualization.kubevirt.emulation: true` instead.
- If an arm64 VM fails to start with `CPU mode 'host-passthrough' ... is not supported by hypervisor`, the node is using software emulation. arm64 guests need KVM.
- Cloud nodes need a size that exposes KVM: a nested-virtualization size on Azure or GCP, or a `.metal` instance type on AWS.
- Live migration needs a `ReadWriteMany` volume for each disk. VM disks use the default StorageClass unless the claim names another, so a VM on `ReadWriteOnce` disks restarts to move between nodes.
- If a DataVolume stays in `WaitForFirstConsumer`, start a VM that uses it. CDI imports into a `WaitForFirstConsumer` StorageClass only after a pod consumes the claim.
- If a VM's disk size, storage class, or source changes, CDI rejects the DataVolume update and the `vms` ResourceSet fails. Restore the old value.
- If a root disk with a source stays pending, run `kubectl describe datavolume <name>-root`. CDI waits for the source claim to exist and be unused, and refuses a disk smaller than the source.
- If a VM stays pending on a host device with `device_handoff` enabled, read the node's Events in `default` for `DeviceGroupRefused` or `DeviceDrainTimeout`.
- virt-operator schedules only on control-plane nodes.

## Security

- `system-virtualization` runs at the `privileged` Pod Security level, because virt-handler runs privileged and mounts host paths.
- Both operators get cluster-wide RBAC from their upstream manifests.
- The `device-handoff` DaemonSet runs privileged with the host PID namespace, and its ServiceAccount can evict any pod. A ValidatingAdmissionPolicy limits its Node writes to the `nvidia.com/gpu.deploy.operands` and `virtualization.windsorcli.dev/operands-owner` labels on its own node.
- `device-handoff` does not check for mounted filesystems or active network interfaces before it takes a device away from the host.
- The `<name>-boot-key` ServiceAccount of a Windows VM can read and reset that VM and open its VNC console. Its Role names each object that it can reach.
- The `windows-answers` Secret holds the `localadmin` password in clear text, and a VM that mounts it shows the password to its guest.
- The blueprint adds no route for a VM console or the CDI upload proxy. Reach them with `virtctl` through the Kubernetes API.
- A guest port is reachable from outside the cluster only when its VM entry lists it in `ports`, which creates a LoadBalancer Service with no source address filter.

## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `kubevirt_pci_host_devices` | `kubevirt/host-devices` is enabled | JSON list of the PCI devices that VMs can request. |
| `kubevirt_device_handoff_drain_timeout` | optional with `kubevirt/device-handoff` | Longest wait for processes to release a device (default `5m`). |
| `kubevirt_vms` | `kubevirt/vms` is enabled | JSON list of VMs. Each entry MUST set every field in the recipe, with `""`, `[]`, or `{}` for an unused one. |

## Components

### `install/kubevirt`

_Enabled when `virtualization.enabled: true`._

virt-operator, vendored from the KubeVirt release manifest and moved into `system-virtualization`, with every image it deploys pinned by digest.

### `install/cdi`

_Enabled when `virtualization.kubevirt.cdi` is true (the default)._

cdi-operator, vendored from the CDI release manifest, with the same namespace move and digest pins.

### `install/cdi/prometheus`

_Enabled when `cdi` is installed and `telemetry.metrics.enabled` is true._

Names `system-telemetry` as the monitoring namespace on cdi-operator, so Prometheus can scrape CDI.

### `resources/kubevirt`

_Enabled when `virtualization.enabled: true`._

The `KubeVirt` resource that virt-operator deploys virt-api, virt-controller, and virt-handler from. It turns off virt-template, so the cluster has no `VirtualMachineTemplate` API.

### `resources/kubevirt/emulation`

_Enabled when `virtualization.kubevirt.emulation: true`. Required on `platform: docker`._

Sets `useEmulation`, so guests run in QEMU software emulation on nodes without KVM. Emulated guests run much slower than guests on KVM. Emulation does not work on arm64 nodes, because KubeVirt accepts only the `host-passthrough` CPU mode there and QEMU emulation rejects it.

### `resources/kubevirt/host-devices`

_Enabled when `virtualization.kubevirt.host_devices` has an entry._

Turns on the `HostDevices` feature gate and lists the PCI devices in `permittedHostDevices`. virt-handler offers a listed device to VMs while the device is bound to `vfio-pci` on its node.

### `resources/kubevirt/device-handoff`

_Enabled when `virtualization.kubevirt.device_handoff.enabled: true`._

A DaemonSet on nodes labelled `virtualization.windsorcli.dev/vfio: "true"` that binds each listed device to `vfio-pci` while a VM requests it, and returns it to its host driver afterward. It comes with its ServiceAccount, RBAC, and ValidatingAdmissionPolicy.

### `resources/kubevirt/cpu-manager`

_Enabled when a VM sets `cpu.dedicated: true`._

Turns on the `CPUManager` feature gate. virt-handler then labels the nodes whose kubelet runs the static CPU manager policy, and a VM with dedicated CPUs schedules only on a labelled node.

### `resources/kubevirt/vms`

_Enabled when `virtualization.vms` has an entry._

A Flux Operator `ResourceSet` that creates a namespace, a `<name>-root` DataVolume (blank, or filled from `diskSource`), a `<name>-cdrom-<n>` DataVolume for each `cdroms` entry with a `url` or `upload`, and a `VirtualMachine` with the VM's `runStrategy` (default `Always`) for each VM. An `upload` DataVolume holds the VM until `virtctl image-upload` fills it. A VM with `ports` also gets a `LoadBalancer` Service named after it, which selects the VM's pod. A VM with a `sysprepSecret` also gets a CD-ROM built from that Secret, which holds a Windows answer file. For a VM with `os: windows` and no `sysprep.secret`, Windsor writes the file into the Secret `windows-answers` in `vms`. A VM with `os: windows`, a blank root disk and a start-on-apply `runStrategy` also gets a `<name>-boot-key` Job, with a script ConfigMap, ServiceAccount, Role and RoleBinding, that sends the up arrow to the guest until it passes the installer's boot prompt, for at most 90 presses. The Job then records the root disk's UID in a `<name>-boot-key` ConfigMap, and later runs exit while that ConfigMap matches the disk. Removing a VM deletes its `VirtualMachine` and keeps its root disk and namespace. CD-ROMs, the sysprep disc included, use the `scsi` bus on arm64 nodes, which is detected from `workstation.arch` on `docker` and `incus` and from `proxmox.arch` on `proxmox`.

### `resources/kubevirt/prometheus`

_Enabled when `telemetry.metrics.enabled` is true._

Sets the monitor namespace and Prometheus ServiceAccount on the `KubeVirt` resource, so virt-operator creates its ServiceMonitor in `system-telemetry`.

### `resources/cdi`

_Enabled when `virtualization.kubevirt.cdi` is true (the default)._

The `CDI` resource, with the `HonorWaitForFirstConsumer` feature gate.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `csi` | always | Supplies the StorageClass for VM disks and imports. |
| `telemetry` | `telemetry.metrics.enabled` | Supplies the `ServiceMonitor` CRD and the Prometheus that scrapes it. |

## See also

- [contexts/_template/facets/addon-virtualization.yaml](../../contexts/_template/facets/addon-virtualization.yaml) for the wiring and `requires:` rules.
- [KubeVirt user guide](https://kubevirt.io/user-guide/) for VirtualMachine and DataVolume manifests.
