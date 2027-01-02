---
title: Virtualization
description: Virtual machines on the cluster with KubeVirt, including PCI passthrough on metal nodes.
sidebar_order: 3
---

Some software only runs on a whole machine, such as a Windows desktop that needs its own graphics card. The core blueprint runs that machine as a *virtual machine* on a cluster node with [KubeVirt](https://kubevirt.io), and declares it in a context's `values.yaml` file.

```yaml
virtualization:
  enabled: true
```

This installs KubeVirt and the *Containerized Data Importer* (CDI), which fills volumes with disk images. The commands in this guide also use `virtctl`, KubeVirt's command-line client.

## Declare a virtual machine

Each entry under `virtualization.vms` is one virtual machine, and its key is the name. The following example declares a Windows 11 machine, `win11`, on the node `worker-1`.

```yaml
virtualization:
  enabled: true
  windows:
    password: ${secret("MyVault", "windows", "password")}
  vms:
    win11:
      os: windows
      node: worker-1
      cpu:
        cores: 8
      memory:
        size: 16Gi
      disk:
        size: 256Gi
      cdroms:
        - url: https://example.com/win11.iso
          size: 8Gi
```

Core creates a VirtualMachine named `win11` and a root disk named `win11-root` in the `vms` namespace. The disk is empty unless [`disk.source`](#fill-the-root-disk-from-a-source) fills it. Set `namespace` on the entry to use another one, except a system namespace. The root disk boots first, followed by each entry of `cdroms` in order, so an empty disk falls through to the installer.

A `cdroms` entry is one of four kinds:

- `image`, a container disk pulled from a registry.
- `url`, a disk image that CDI imports over HTTP into a volume of the given `size`.
- `upload: true`, an empty volume of the given `size` that you fill with `virtctl image-upload`.
- `pvc`, a claim that already exists in the VM's namespace.

Core names the volume of a `url` or `upload` entry `<name>-cdrom-<n>`, where `<n>` is the entry's position in `cdroms`, counted from 0. A *preference* is a named set of KubeVirt guest settings, such as the firmware and device models, and `preference` selects one for the entry. The root disk uses the StorageClass in `disk.storage_class`. Without it, the disk uses `replicated` on `topology: ha` with a replicated storage driver, and the default StorageClass otherwise.

> [!IMPORTANT]
> Choose `disk.size`, `disk.storage_class`, and `disk.source` before the first apply. CDI rejects a change to any of them on an existing disk.

### Import an installer

A `url` entry makes Core create a DataVolume that downloads the file and attaches it as a CD-ROM, so no upload step is needed. `size` must be at least the size of the file. Microsoft's consumer download links expire, so Core sets no default. Host the ISO yourself and set `url` to it.

To upload a file from your own computer, set `upload: true`.

```yaml
virtualization:
  vms:
    win11:
      cdroms:
        - upload: true
          size: 10Gi
```

Core creates a DataVolume named `win11-cdrom-0` that waits for the file, and the virtual machine does not start until the upload finishes. Apply the change, open a tunnel to the CDI upload proxy, and leave it running.

```bash
windsor exec -- kubectl -n system-virtualization port-forward svc/cdi-uploadproxy 8443:443
```

Then upload the file from a second terminal. `--no-create` writes into the volume that Core made.

```bash
windsor exec -- virtctl image-upload dv win11-cdrom-0 --no-create --namespace vms \
  --image-path ./win11.iso --uploadproxy-url https://127.0.0.1:8443 --insecure
```

On a StorageClass that binds on first use, the volume gets a node only when the machine asks to start. Keep `run_strategy` at `Always` while you upload. With `Manual`, run `virtctl start` first. Until the volume has a node, `virtctl` stops with `cannot upload to DataVolume in WaitForFirstConsumer phase` or `PendingPopulation phase`.

A `pvc` entry attaches a claim that you fill yourself, and KubeVirt does not wait for an upload into it. A machine that starts while `virtctl` is still writing locks the disk image, and the upload fails with `Failed to get "write" lock`. Set `run_strategy: Halted` on the machine before you apply the entry. Upload the file, and remove `run_strategy` after `virtctl` reports that processing completed.

```bash
windsor exec -- virtctl image-upload pvc win11-iso --namespace vms --size 10Gi \
  --image-path ./win11.iso --uploadproxy-url https://127.0.0.1:8443 --insecure --force-bind
```

`--force-bind` provisions the claim before any VM uses it, so pick a StorageClass whose volumes the VM's node can reach.

### Install Windows unattended

`os: windows` installs Windows 11 Pro without clicks. The entry gets the `windows.11.virtio` preference, a CD of virtio drivers, and an *answer file* that Windows Setup reads its choices from. The file loads the storage and network drivers, erases the root disk and installs Windows on it, creates the administrator `localadmin`, turns on Remote Desktop with its firewall rules, and installs the virtio guest tools. The language and keyboard are `en-US`, and Windows stays unactivated until you enter your own key. Unattended installs work on amd64 nodes only, because the answer file targets `amd64` and KubeVirt rejects the Secure Boot setting of the preference on arm64.

Every `os: windows` machine shares the password in `virtualization.windows.password`, which accepts a `${secret(...)}` reference. The password MUST NOT contain `]]>`. Windsor writes the answer file into the Secret `windows-answers` in the `vms` namespace, so these machines stay in that namespace.

For a different edition, language, or account, write your own `autounattend.xml`, starting from [the built-in one](../../contexts/_template/facets/addon-virtualization.yaml). Create a Secret that holds it under that key, in the VM's namespace.

```bash
windsor exec -- kubectl -n vms create secret generic win11-answers --from-file=autounattend.xml
```

Then name the Secret on the entry, which replaces the generated file.

```yaml
virtualization:
  vms:
    win11:
      sysprep:
        secret: win11-answers
```

A *generalized* disk, one prepared with `sysprep /generalize`, reads the same kind of Secret on its first boot. Its answer file keeps the `specialize` and `oobeSystem` passes.

#### Skip the boot prompt

The Windows installer ISO waits at "Press any key to boot from CD or DVD" before an answer file is read. For an `os: windows` machine with an empty root disk and a `run_strategy` of `Always` or `RerunOnFailure`, Core adds a Job named `<name>-boot-key`. When the machine starts, the Job presses the up arrow in the guest once a second through the machine's VNC console, which disconnects an open `virtctl vnc` session. It stops when KubeVirt's metrics show more than 32 MiB read from the machine's disks, which means the guest has left the prompt, or after 90 presses. Its ServiceAccount can open the VNC console of this one machine and reset it, read its root disk's claim, and write a ConfigMap named `<name>-boot-key`. Once the Job presses the key, or finds a machine that has read more than 32 MiB or run for more than 2 minutes, it records the root disk's UID in that ConfigMap. A later run of the Job exits at once while the ConfigMap holds the current disk's UID, and a machine with `disk.source` has no Job.

With `run_strategy: Manual` or `Halted`, press a key in `virtctl vnc` right after you start the machine, or import an ISO that boots without the prompt. To build one, mount the installer on a Windows machine (drive `E:` here) and run these in the Deployment and Imaging Tools Environment of the [Windows ADK](https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install).

```bat
xcopy E:\ C:\win11 /E /H /I
```

```bat
oscdimg -m -o -u2 -udfver102 -bootdata:1#pEF,e,bC:\win11\efi\microsoft\boot\efisys_noprompt.bin C:\win11 C:\win11-noprompt.iso
```

The new ISO boots through UEFI only, which `windows.11.virtio` uses.

#### Detach the installer

When Windows reaches the desktop, replace `os: windows` with `preference: windows.11.virtio` and remove the installer's `cdroms` entry. Then restart the virtual machine with `virtctl restart`. The driver and answer CDs go with `os`. `windsor apply --prune` then deletes `windows-answers` if no other machine uses it. Delete a Secret you created yourself.

> [!CAUTION]
> The built-in answer file erases the root disk each time Setup runs it. With an installer that boots without a prompt still attached, a root disk that fails to boot is erased and reinstalled. Anyone signed in to the guest can also read the password from the answer CD.

### Start and stop

Core declares each virtual machine with the `Always` run strategy, so it starts when applied and restarts when it stops. `run_strategy` takes any KubeVirt value. Set `Manual` to start and stop it yourself, or `Halted` to keep it stopped. With `Always`, a `virtctl stop` lasts only until the next reconcile.

```yaml
virtualization:
  vms:
    win11:
      run_strategy: Manual
```

```bash
windsor exec -- virtctl start win11 --namespace vms
```

```bash
windsor exec -- virtctl vnc win11 --namespace vms
```

```bash
windsor exec -- virtctl stop win11 --namespace vms
```

### Connect from your network

`virtctl` reaches a virtual machine through the Kubernetes API, which is too slow for a remote desktop. Each virtual machine connects to the pod network behind NAT, so it can open connections out while nothing outside the cluster can reach it. `expose` publishes the guest ports you list at an address on your LAN. The following example publishes Remote Desktop for `win11`.

```yaml
virtualization:
  vms:
    win11:
      expose:
        ip: 10.5.1.30
        ports:
          - port: 3389
          - port: 3389
            protocol: UDP
```

Core creates a LoadBalancer Service named `win11` in the VM's namespace. Its address comes from `network.loadbalancer_ips`, the range the cluster's load balancer hands out. `ip` pins one address in that range, and without it the load balancer picks a free one. `protocol` is `TCP` unless you set `UDP`. Read the address from the Service.

```bash
windsor exec -- kubectl -n vms get svc win11
```

Connect your Remote Desktop client to that address. An unattended install with `os: windows` leaves Remote Desktop on. On a guest you installed another way, turn it on in the system settings, which needs a Pro, Enterprise, or Education edition. Core creates no DNS record for the address, so add one to your own DNS server if you want a name.

> [!WARNING]
> Any device that can reach the address can try to sign in to the guest. Give the guest account a strong password, and do not forward the port from your router.

## Fill the root disk from a source

Installing an operating system by hand for every virtual machine takes time, and the result differs from one install to the next. `disk.source` fills the root disk from an existing one when Core creates it. The following example declares a second machine that starts as a copy of the claim `win11-golden`.

```yaml
virtualization:
  vms:
    win11-b:
      node: worker-1
      preference: windows.11.virtio
      cpu:
        cores: 8
      memory:
        size: 16Gi
      disk:
        size: 256Gi
        source:
          pvc: win11-golden
```

`source` takes exactly one of three keys:

- `pvc` clones a claim, written as `name` in the VM's namespace or as `namespace/name`.
- `image` imports a container disk from a registry that needs no credentials.
- `url` imports a disk image over HTTP or HTTPS, also without credentials.

`disk.size` must be at least the size of the source. For `image` and `url`, that is the virtual size of the disk image, which can be much larger than the file. A claim in another namespace can be cloned, but that namespace has to exist before you apply, or the apply fails for every virtual machine. The clone needs no extra RBAC, since Flux Operator creates the disk with cluster-wide permissions.

The copy takes a while, and the virtual machine cannot boot until it finishes. On a StorageClass that binds on first use, it begins when you start the machine. CDI also waits while the source claim is missing or in use by a running pod. The DataVolume shows where it is.

```bash
windsor exec -- kubectl describe datavolume win11-b-root --namespace vms
```

### Make a reusable Windows image

A *golden image* is a disk that you install once and copy for each new machine. For Windows, run *Sysprep* on it first, which removes the identity of the installed machine so that every copy sets up its own.

Finish the installation, including the virtio drivers. Turn off BitLocker or device encryption and wait for decryption to finish, because Sysprep refuses an encrypted disk. Then run the following in the guest, which generalizes Windows and shuts it down.

```powershell
C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown
```

Leave the virtual machine stopped until the copy is done, since booting it sets Windows up again. Save the following as `win11-golden.yaml`. It copies the root disk of `win11` into a claim that no virtual machine owns, and `storage` must be at least the size of that disk.

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata:
  name: win11-golden
  namespace: vms
  annotations:
    cdi.kubevirt.io/storage.bind.immediate.requested: "true"
spec:
  source:
    pvc:
      namespace: vms
      name: win11-root
  storage:
    accessModes: [ReadWriteOnce]
    resources:
      requests:
        storage: 256Gi
```

```bash
windsor exec -- kubectl apply -f win11-golden.yaml
```

```bash
windsor exec -- kubectl wait datavolume win11-golden --namespace vms --for=condition=Ready --timeout=60m
```

New virtual machines can now set `source.pvc: win11-golden`, and each boots into Windows' first-run setup. The image exists only in the cluster, so rebuilding the cluster loses it.

### Replace the disk of an existing machine

Core fills a root disk once. If you add, change, or remove `disk.source` on a virtual machine whose disk exists, CDI rejects the update and the disk keeps its contents. The `vms` ResourceSet then fails, which holds back changes to every virtual machine until you restore the old value. The same applies when you add a removed machine back with a different source.

To rebuild a machine from a source, delete its disk after you set the new value.

> [!WARNING]
> Deleting the root disk destroys everything on it. Check that the source is `Ready` and copy off what you need first.

Set `disk.source`, apply, and stop the virtual machine. Delete the disk.

```bash
windsor exec -- kubectl delete datavolume win11-root --namespace vms
```

Then ask Flux to create it again, and start the machine.

```bash
windsor exec -- kubectl -n system-virtualization annotate resourceset vms reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite
```

## Pass PCI devices through

A graphics card or USB controller can be handed to a virtual machine on platform `metal`. The device needs three settings: the node loads the drivers that detach it, the cluster permits it, and the virtual machine requests it.

```yaml
virtualization:
  enabled: true
  kubevirt:
    host_devices:
      - resource: nvidia.com/GA106_RTX_A2000_12GB
        selector: "10de:2571"
      - resource: nvidia.com/GA106_AUDIO
        selector: "10de:228e"
  vms:
    win11:
      host_devices:
        - nvidia.com/GA106_RTX_A2000_12GB
        - nvidia.com/GA106_AUDIO
cluster:
  workers:
    nodes:
      worker-1:
        devices:
          vfio: ["10de:2571", "10de:228e"]
```

`devices.vfio` lists PCI vendor and device ids, and loads the `vfio_pci` and `vfio_iommu_type1` kernel modules on the node. Each `virtualization.kubevirt.host_devices` entry gives one of those ids a *resource name*, and a virtual machine's `host_devices` requests devices by that name. The listing shows only the keys that passthrough adds, so keep the rest of the `win11` entry and the node. The node also needs its IOMMU turned on in the firmware.

### Let the cluster move the devices

A device stays with its normal driver until something binds it to `vfio-pci`. When a container workload such as a model server uses the same graphics card as a virtual machine, `virtualization.kubevirt.device_handoff` makes the move each time the virtual machine starts and stops.

```yaml
virtualization:
  kubevirt:
    device_handoff:
      enabled: true
      drain_timeout: 5m
```

Windsor labels each node that sets `devices.vfio` with `virtualization.windsorcli.dev/vfio: "true"` and runs a controller on it. The controller manages only the devices whose id is a `selector` in `virtualization.kubevirt.host_devices`, so declare every function of a card, including its audio function.

When a virtual machine instance requests one of those resources on the node, the controller takes the device's whole IOMMU group. For an NVIDIA card it sets the node label `nvidia.com/gpu.deploy.operands=false`, evicts the pods that request `nvidia.com/gpu`, and turns off persistence mode. It then waits for processes to close the device files, binds the group to `vfio-pci`, and restarts `virt-handler` on the node so the node advertises the resource. After the last virtual machine that requests the device stops, the controller waits for its `virt-launcher` pod to leave and for processes to close the device files. It then returns the group to its normal drivers and restores the NVIDIA components. The wait has no timeout, and the controller log names the processes that still hold the device. It restores the label only when it set it, and marks that with the node label `virtualization.windsorcli.dev/operands-owner`, so a `nvidia.com/gpu.deploy.operands=false` label that you set stays.

> [!WARNING]
> Starting a virtual machine that requests an NVIDIA card evicts every pod on the node that requests `nvidia.com/gpu`, including pods that use a second card.

The controller waits only for processes that hold a device file open. It does not check for mounted filesystems or active network interfaces, so do not list a disk or network controller in `host_devices` while the node uses it.

The controller records an Event on the node when it cannot finish a move. `DeviceGroupRefused` means the IOMMU group holds a device that has a driver and is not in `host_devices`. `DeviceDrainTimeout` means a process still held the device after `drain_timeout`, and the controller undid the move. `DeviceReturnFailed` means the device did not bind back to its driver and remains on `vfio-pci`.

```bash
windsor exec -- kubectl get events -n default --field-selector involvedObject.kind=Node
```

### Bind the devices by hand

Without `device_handoff`, you bind each device yourself. Stop every workload that uses it first, because the unbind waits for them. Open a privileged shell on the node.

```bash
windsor exec -- kubectl -n system-virtualization debug node/worker-1 -it --profile=sysadmin --image=busybox
```

In that shell, bind each device by its PCI address. Every other device in the same IOMMU group must also be bound to `vfio-pci` or have no driver.

```bash
for dev in 0000:01:00.0 0000:01:00.1; do
  echo vfio-pci > /sys/bus/pci/devices/$dev/driver_override
  [ -e /sys/bus/pci/devices/$dev/driver ] && echo $dev > /sys/bus/pci/devices/$dev/driver/unbind
  echo $dev > /sys/bus/pci/drivers_probe
done
```

Then restart KubeVirt's agent on that node so it finds the devices, and start the virtual machine.

```bash
windsor exec -- kubectl -n system-virtualization delete pod -l kubevirt.io=virt-handler --field-selector spec.nodeName=worker-1
```

To return the devices to the cluster, stop the virtual machine, run the following in the node shell, and restart the agent again.

```bash
for dev in 0000:01:00.0 0000:01:00.1; do
  echo > /sys/bus/pci/devices/$dev/driver_override
  echo $dev > /sys/bus/pci/devices/$dev/driver/unbind
  echo $dev > /sys/bus/pci/drivers_probe
done
```

A reboot also returns every device to its normal driver.

## Dedicate CPUs and memory

A game or a real-time workload stutters when its virtual CPUs share cores with other pods. Dedicated CPUs and 1 GiB *hugepages*, large memory pages reserved on the node, give the virtual machine its own. Both are node settings on platform `metal`, and the virtual machine asks for them.

```yaml
virtualization:
  vms:
    win11:
      cpu:
        cores: 8
        dedicated: true
      memory:
        size: 16Gi
        hugepages: 1Gi
cluster:
  workers:
    nodes:
      worker-1:
        hugepages:
          1Gi: 16
        cpu_manager:
          policy: static
          reserved: "0-1"
```

`cpu_manager.policy: static` lets the kubelet pin CPUs to a pod, and `reserved` names the CPUs it keeps for the system. `hugepages` counts the pages to reserve, which no other pod can use. A virtual machine's `cores` must fit in the CPUs left outside `reserved`.

The kernel may reserve fewer pages than you asked for on a running node, where memory is already fragmented. Check the node after applying the change.

```bash
windsor exec -- kubectl get node worker-1 -o jsonpath='{.status.allocatable.hugepages-1Gi}'
```

If the value is lower than the count, reboot the node.

## Remove a virtual machine

Deleting the entry from `virtualization.vms` deletes the VirtualMachine. The root disk and the namespace stay, and adding the entry back under the same name reuses the disk. Deleting the `win11-root` DataVolume or the `vms` namespace by hand destroys the disk.

A preference such as `windows.11.virtio` also keeps the guest's TPM and firmware settings in a volume that belongs to the VirtualMachine, so removing the entry deletes them.

> [!CAUTION]
> Save the BitLocker recovery key before you remove a Windows virtual machine. The new TPM cannot unlock the old disk.

## Requirements

Windsor rejects these combinations when it validates the configuration:

- `virtualization.vms` with `virtualization.kubevirt.cdi: false`, because the root disk is a CDI volume.
- A virtual machine `host_devices` entry that is not a `resource` in `virtualization.kubevirt.host_devices`.
- A `virtualization.kubevirt.host_devices` `selector` that no node lists in `devices.vfio`.
- `virtualization.kubevirt.device_handoff.enabled` with no `virtualization.kubevirt.host_devices`.
- On platform `metal`, a virtual machine `node` that is not a declared node's hostname.
- A virtual machine `namespace` that starts with `kube-` or `system-`.
- `os: windows` without `virtualization.windows.password`, unless the entry sets `sysprep.secret`.
- `os: windows` outside the `vms` namespace, unless the entry sets `sysprep.secret`.
- `expose` on platform `aws`, `azure`, `gcp`, or `hetzner`, with `workstation.runtime: docker-desktop`, or with `network.loadbalancer_driver: none`.
- `expose` with kube-vip or MetalLB when both gateways use `service_type: NodePort`.
- `expose` without `network.loadbalancer_ips`, or with an `ip` outside that range.
- The same `expose.ip` on two virtual machines, or the same port and protocol listed twice.
- `expose` on a virtual machine whose name starts with a digit.
- `cpu.dedicated: true` or `memory.hugepages` on a node without the matching `cpu_manager` or `hugepages` setting.
- `virtualization.enabled` on platform `docker` without `virtualization.kubevirt.emulation: true`.

## Reference

- [kustomize/virtualization](../../kustomize/virtualization)
