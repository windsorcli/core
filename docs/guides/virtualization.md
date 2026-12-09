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

Each entry under `virtualization.vms` is one virtual machine, and its key is the name. The following example declares `win11` on the node `worker-1`, with an installer image on a second drive.

```yaml
virtualization:
  enabled: true
  vms:
    win11:
      node: worker-1
      preference: windows.11.virtio
      cpu:
        cores: 8
      memory:
        size: 16Gi
      disk:
        size: 256Gi
      cdroms:
        - image: quay.io/kubevirt/virtio-container-disk:v1.10.0
        - pvc: win11-iso
```

Core creates a VirtualMachine named `win11` and an empty root disk named `win11-root` in the `vms` namespace. Set `namespace` on the entry to use another one, except a system namespace. `preference` names a KubeVirt cluster preference, which supplies guest settings such as the firmware and device models. The root disk boots first, followed by each entry of `cdroms` in order, so an empty disk falls through to the installer.

A `cdroms` entry is either `image`, a container disk pulled from a registry, or `pvc`, a claim that already exists in the VM's namespace. The example's `image` holds the virtio drivers that Windows Setup needs to see the disk and the network. The root disk uses the default StorageClass unless `disk.storage_class` names another.

> [!IMPORTANT]
> Choose `disk.size` and `disk.storage_class` before the first apply. CDI rejects a change to either on an existing disk.

### Upload an installer

The `win11-iso` claim holds the Windows installer, which you download and upload yourself. The namespace appears when Core applies the virtual machine. Open a tunnel to the CDI upload proxy, and leave it running.

```bash
windsor exec -- kubectl -n system-virtualization port-forward svc/cdi-uploadproxy 8443:443
```

In a second terminal, upload the file.

```bash
windsor exec -- virtctl image-upload pvc win11-iso --namespace vms --size 8Gi \
  --image-path ./win11.iso --uploadproxy-url https://127.0.0.1:8443 --insecure --force-bind
```

`--size` must be at least the size of the file. `--force-bind` provisions the claim before any VM uses it, so pick a StorageClass whose volumes the VM's node can reach.

### Install Windows unattended

Windows Setup takes its choices from an *answer file* when it finds one, and then installs without clicks. `sysprep.secret` names a Secret in the VM's namespace that holds the file, and KubeVirt attaches it as one more CD-ROM, which never boots. Add the key to the `win11` entry.

```yaml
virtualization:
  vms:
    win11:
      sysprep:
        secret: win11-answers
```

The following `autounattend.xml` loads the virtio storage and network drivers, installs Windows 11 Pro on the root disk, creates the administrator `localadmin`, and turns on Remote Desktop with its firewall rules. Replace `CHANGE-ME` with a password. The product key is the generic key for Pro, which selects the edition and leaves Windows unactivated.

```xml
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <SetupUILanguage>
        <UILanguage>en-US</UILanguage>
      </SetupUILanguage>
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-PnpCustomizationsWinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DriverPaths>
        <!-- The virtio CD can be drive D, E or F. -->
        <PathAndCredentials wcm:action="add" wcm:keyValue="1">
          <Path>D:\viostor\w11\amd64</Path>
        </PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="2">
          <Path>E:\viostor\w11\amd64</Path>
        </PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="3">
          <Path>F:\viostor\w11\amd64</Path>
        </PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="4">
          <Path>D:\NetKVM\w11\amd64</Path>
        </PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="5">
          <Path>E:\NetKVM\w11\amd64</Path>
        </PathAndCredentials>
        <PathAndCredentials wcm:action="add" wcm:keyValue="6">
          <Path>F:\NetKVM\w11\amd64</Path>
        </PathAndCredentials>
      </DriverPaths>
    </component>
    <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <DiskConfiguration>
        <Disk wcm:action="add">
          <DiskID>0</DiskID>
          <WillWipeDisk>true</WillWipeDisk>
          <CreatePartitions>
            <CreatePartition wcm:action="add">
              <Order>1</Order>
              <Type>EFI</Type>
              <Size>300</Size>
            </CreatePartition>
            <CreatePartition wcm:action="add">
              <Order>2</Order>
              <Type>MSR</Type>
              <Size>16</Size>
            </CreatePartition>
            <CreatePartition wcm:action="add">
              <Order>3</Order>
              <Type>Primary</Type>
              <Extend>true</Extend>
            </CreatePartition>
          </CreatePartitions>
          <ModifyPartitions>
            <ModifyPartition wcm:action="add">
              <Order>1</Order>
              <PartitionID>1</PartitionID>
              <Format>FAT32</Format>
              <Label>System</Label>
            </ModifyPartition>
            <ModifyPartition wcm:action="add">
              <Order>2</Order>
              <PartitionID>3</PartitionID>
              <Format>NTFS</Format>
              <Label>Windows</Label>
              <Letter>C</Letter>
            </ModifyPartition>
          </ModifyPartitions>
        </Disk>
      </DiskConfiguration>
      <ImageInstall>
        <OSImage>
          <InstallFrom>
            <MetaData wcm:action="add">
              <Key>/IMAGE/NAME</Key>
              <Value>Windows 11 Pro</Value>
            </MetaData>
          </InstallFrom>
          <InstallTo>
            <DiskID>0</DiskID>
            <PartitionID>3</PartitionID>
          </InstallTo>
        </OSImage>
      </ImageInstall>
      <UserData>
        <ProductKey>
          <Key>VK7JG-NPHTM-C97JM-9MPGT-3V66T</Key>
        </ProductKey>
        <AcceptEula>true</AcceptEula>
      </UserData>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-TerminalServices-LocalSessionManager" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <fDenyTSConnections>false</fDenyTSConnections>
    </component>
    <component name="Networking-MPSSVC-Svc" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <FirewallGroups>
        <FirewallGroup wcm:action="add" wcm:keyValue="RemoteDesktop">
          <Active>true</Active>
          <!-- The Remote Desktop rule group, in every display language. -->
          <Group>@FirewallAPI.dll,-28752</Group>
          <Profile>all</Profile>
        </FirewallGroup>
      </FirewallGroups>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>localadmin</Name>
            <Group>Administrators</Group>
            <Password>
              <Value>CHANGE-ME</Value>
              <PlainText>true</PlainText>
            </Password>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
    </component>
  </settings>
</unattend>
```

Create the Secret with the key `autounattend.xml`, which is the name Windows searches for at the root of a CD. The file holds a password, so keep it out of version control.

```bash
windsor exec -- kubectl -n vms create secret generic win11-answers --from-file=autounattend.xml
```

A *generalized* disk, one prepared with `sysprep /generalize`, reads the same Secret on its first boot. Its answer file keeps the `specialize` and `oobeSystem` passes under the same key.

#### Skip the boot prompt

The Windows installer ISO waits at "Press any key to boot from CD or DVD" before an answer file is read. You can press a key in `virtctl vnc` right after you start the virtual machine, or upload an ISO that boots without the prompt. To build one, mount the installer on a Windows machine (drive `E:` here) and run these in the Deployment and Imaging Tools Environment of the [Windows ADK](https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install).

```bat
xcopy E:\ C:\win11 /E /H /I
```

```bat
oscdimg -m -o -u2 -udfver102 -bootdata:1#pEF,e,bC:\win11\efi\microsoft\boot\efisys_noprompt.bin C:\win11 C:\win11-noprompt.iso
```

The new ISO boots through UEFI only, which `windows.11.virtio` uses.

#### Detach the installer

When Windows reaches the desktop, remove `sysprep` and the installer's `cdroms` entry, then stop and start the virtual machine. Delete the Secret too.

```bash
windsor exec -- kubectl -n vms delete secret win11-answers
```

> [!CAUTION]
> The sample erases the root disk each time Setup runs it. With an installer that boots without a prompt still attached, a root disk that fails to boot is erased and reinstalled. Anyone signed in to the guest can also read the password from the CD.

### Start and stop

Core declares each virtual machine with the `Manual` run strategy, so it runs when you start it.

```bash
windsor exec -- virtctl start win11 --namespace vms
```

```bash
windsor exec -- virtctl vnc win11 --namespace vms
```

```bash
windsor exec -- virtctl stop win11 --namespace vms
```

Each virtual machine connects to the pod network behind NAT. It can open connections out, and the blueprint adds no route to it from outside the cluster.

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

### Bind the devices

A device stays with its normal driver until you bind it to `vfio-pci`. Stop every workload that uses it first, because the unbind waits for them. Open a privileged shell on the node.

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
- On platform `metal`, a virtual machine `node` that is not a declared node's hostname.
- A virtual machine `namespace` that starts with `kube-` or `system-`.
- `cpu.dedicated: true` or `memory.hugepages` on a node without the matching `cpu_manager` or `hugepages` setting.
- `virtualization.enabled` on platform `docker` without `virtualization.kubevirt.emulation: true`.

## Reference

- [kustomize/virtualization](../../kustomize/virtualization)
