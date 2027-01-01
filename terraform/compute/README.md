---
title: Compute
description: Talos compute substrate across Docker, Hyper-V, Incus, Nutanix AHV, and Proxmox VE.
stack_backing: Docker · Hyper-V · Incus · Proxmox · Hetzner · EC2
---

The compute category has three drivers that provision Talos nodes on
local hardware. `docker` runs nodes as containers and is the default
on macOS and Linux dev machines. `hyperv` runs them as VMs on a
Windows host. `incus` runs them as VMs on Linux. `proxmox` runs them
as VMs on the nodes of a Proxmox VE cluster. The driver is selected by `platform`. Managed-cloud platforms (`aws`, `azure`) and
bare-metal (`metal`) don't use a compute module: EKS and AKS
provision their own nodes, and `metal` expects nodes that already
exist. The one exception is `aws` with `cluster.driver: talos`, which
launches the nodes as EC2 instances instead of an EKS cluster.

Compute always runs before the `cluster/talos` module, which then
reaches the provisioned nodes through the Talos API. Node sizing
(count, CPU, memory, disks) comes from `cluster.controlplanes` and
`cluster.workers` and is the same across the drivers.

## Recipes

### Docker (macOS or Linux dev)

```mermaid
flowchart LR
  socket[Docker socket]

  subgraph bridge[Docker bridge]
    cp[talos-controlplane-1<br/>container]
    w[talos-worker-1<br/>container]
  end

  socket --> cp
  socket --> w
```

```yaml
platform: docker
workstation:
  runtime: docker-desktop    # or colima, docker
cluster:
  driver: talos
  controlplanes:
    count: 1
    schedulable: true
  workers:
    count: 0
topology: single-node
```

The module provisions Talos containers against the local Docker
socket. They attach to the bridge network that the workstation step
created. `workstation.runtime: docker-desktop` is the macOS path and
forces flannel CNI, because Cilium has no working transport over the
desktop loopback. `colima` is the lighter macOS alternative, and
plain `docker` is the Linux engine path.

### Hyper-V (Windows host)

```mermaid
flowchart LR
  prov[terraform-provider-hyperv]

  subgraph hv[Hyper-V NAT switch]
    cp[talos-controlplane-1<br/>VM]
    w[talos-worker-1<br/>VM]
    netnat[NetNat<br/>host:6443 → cp:6443]
  end

  prov --> cp
  prov --> w
  prov --> netnat
  netnat -.forwards.-> cp
```

```yaml
platform: hyperv
cluster:
  driver: talos
  endpoint: https://192.168.3.77:6443
  controlplanes:
    count: 1
    cpu: 4
    memory: 8
  workers:
    count: 1
    root_disk_size: 30
```

The module provisions Talos VMs on a Windows host running Hyper-V
(Pro, Enterprise, or Server). It reaches the host over SSH using the
credentials in the context's `environment:` block. The VMs live on a
NAT switch (private to the host) and a Windows NetNat rule forwards
the host's port 6443 to the control plane VM, so `cluster.endpoint`
can reach the apiserver from outside the host.

Each cluster VM boots into Talos maintenance mode. A small seed ISO
gives it a hostname and its network settings, and holds no machine
configuration or secrets. `cluster/talos` applies the machine
configuration over the Talos API, through the host's port forwards on
a NAT switch, and applies later changes to the running nodes.

### Proxmox VE

```mermaid
flowchart LR
  prov[terraform-provider-proxmox]

  subgraph node[Proxmox VE node]
    img[proxmox_download_file<br/>Talos nocloud image]
    cp[talos-controlplane<br/>VM]
    w[talos-worker<br/>VM]
  end

  prov --> img
  prov --> cp
  prov --> w
  img -.import_from.-> cp
  img -.import_from.-> w
```

```yaml
platform: proxmox
proxmox:
  nodes: [pve]
network:
  cidr_block: 192.168.10.0/24
gateway:
  internal:
    ip: 192.168.10.100
cluster:
  driver: talos
  controlplanes:
    count: 1
  workers:
    count: 1
```

The module provisions Talos VMs on one Proxmox VE node through its
API, authenticated by the `PROXMOX_VE_*` variables in the context's
`environment:` block. The node downloads the Talos nocloud image into
its import storage, and each VM imports it as the root disk. A
Proxmox cloud-init drive gives each node its static address on the
bridge, and `cluster/talos` then applies the machineconfig over the
Talos API.

### Incus (Linux host)

```mermaid
flowchart LR
  prov[terraform-provider-incus]

  subgraph bridge[LXC bridge]
    cp[talos-controlplane-1<br/>KVM VM]
    w[talos-worker-1<br/>KVM VM]
  end

  prov --> cp
  prov --> w
```

```yaml
platform: incus
workstation:
  arch: amd64
cluster:
  driver: talos
  controlplanes:
    count: 1
  workers:
    count: 1
```

The module provisions Talos VMs on a local Incus daemon (KVM-backed).
Use it for real VM isolation, nested KVM, or kernel features that
Docker on macOS can't expose. `workstation.arch` selects the Talos
image architecture.

## Operations

When `cluster/talos` hangs waiting for nodes, compute either didn't
run or its outputs aren't visible to the cluster step. The cluster
fans out from `terraform_output("compute", ...)`, so check the
terraform plan for the compute step first.

Docker Desktop ignores `cluster.cni.driver: cilium`. Cilium has no
transport over the desktop loopback, so the workstation facet forces
flannel regardless. Use Colima or Incus if Cilium is required
locally.

When the Hyper-V provider can't reach the host, the usual cause is
that the SSH host key isn't in the operator's `~/.ssh/known_hosts`.
The provider refuses unknown hosts, and the failure surfaces during
`terraform plan`.

When the Proxmox image download fails with a content type error, the
image datastore doesn't allow `import`. Enable it with `pvesm set
<datastore> --content iso,vztmpl,backup,import`.

A LoadBalancer gateway needs an address on the bridge in
`gateway.<name>.ip`, outside the DHCP scope and the node addresses.

If you intend to use Longhorn, the default `root_disk_size` is too
small. Longhorn needs a dedicated disk via `cluster.workers.disks`;
the root disk is for the OS only.

A single-node cluster with `controlplanes.count: 1` and
`workers.count: 0` only schedules pods when
`controlplanes.schedulable: true`. The `topology: single-node` preset
sets this automatically.

## Security

The Docker driver uses the host Docker socket and runs Talos
containers privileged. That's root-equivalent on the host and isn't
intended for shared developer machines.

The Hyper-V driver needs Administrator credentials to the Windows
host. The credentials live in the context's `environment:` block and
should come from a secrets manager via `windsor exec`, not from a
plaintext file.

The Proxmox driver needs a Proxmox user, by password or API token,
whose roles are scoped to a Windsor resource pool, the VM and image
datastores, the bridge, and `Sys.AccessNetwork` on the node. Keep the
password or token in a secrets manager and reference it from the
context's `environment:` block, not from a plaintext file.

Incus VMs run as full KVM instances with host-isolated kernels. Talos
machine secrets are generated per cluster and never leave the
operator's workstation in cleartext.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [aws-ec2](aws-ec2/) — Launches Talos Linux nodes on EC2 for the aws platform when the cluster driver is talos.
- [docker](docker/) — Talos containers on Docker.
- [hcloud](hcloud/) — Provisions Talos Linux nodes on Hetzner Cloud.
- [hyperv](hyperv/) — Talos VMs on Hyper-V (Windows host).
- [incus](incus/) — Talos VMs on Incus.
- [nutanix](nutanix/) — Talos VMs on Nutanix AHV.
- [proxmox](proxmox/) — Talos VMs on Proxmox VE.
- [vsphere](vsphere/) — Talos VMs on VMware vSphere.
<!-- END_TERRAFORM_MODULES -->

## See also

- [../cluster/](../cluster/) for the Talos control plane that adopts the compute nodes.
- [../workstation/](../workstation/) for the host-side networking (registry, DNS) that local clusters depend on.
- [../network/](../network/) for the cloud networking modules, which are skipped on local compute.
