---
title: Bare-metal workers
description: Join physical machines, such as a Raspberry Pi or a mini PC, to a Talos cluster whose other nodes are VMs.
sidebar_order: 3
---

A cluster on Incus, Proxmox, vSphere, or Hyper-V runs its nodes as VMs. A home lab often has hardware that does not fit that model: a Raspberry Pi that should run edge workloads, or a mini PC with a fast NVMe drive that should back storage. A *metal worker* is a physical machine that joins the cluster as a worker beside the VM workers. Windsor does not create it. You boot the machine into Talos, and Windsor applies the cluster's machine config to it and adds it to the cluster.

```mermaid
flowchart LR
  subgraph host["Virtualization host"]
    cp["VM controlplane-1"]
    w["VM workers worker-1 to worker-3"]
  end
  subgraph lan["Same network"]
    pi["Pi 4 pi-1, pi-2 (platform: metal)"]
    mini["amd64 minisforum-1 (platform: metal)"]
  end
  cp --- w
  cp --- pi
  cp --- mini
```

Metal workers are supported when `platform` is `incus`, `proxmox`, `vsphere`, or `hyperv`. Control planes are always VMs; `platform: metal` on `cluster.controlplanes` is rejected.

## Preparing the machine

Windsor needs to reach the machine's Talos API, so the machine has to be booted into Talos and have an address on the network the cluster uses. Write the Talos image for the machine's architecture to its boot media (an SD card for a Raspberry Pi, a USB installer for a mini PC), power it on, and note the address it receives. Give it a DHCP reservation or a static address, because the address goes into `values.yaml`.

Windsor installs and upgrades Talos on the machine from a Talos Image Factory installer at `talos.talos_version`. For a single-board computer, set `board` to the Image Factory overlay name so the installer carries that board's firmware and bootloader. A Raspberry Pi 4 uses `rpi_generic` and a Raspberry Pi 5 uses `rpi_5`. A machine with no `board` uses the stock metal installer, which is right for an amd64 PC.

## Declaring metal workers

A metal worker is an entry in `cluster.workers.nodes` that sets `platform: metal`. Each entry needs `node` or `endpoint` so Windsor can reach it. The pool-level key `cluster.workers.platform: metal` makes every entry in `nodes` metal and leaves the cluster with no VM workers.

```yaml
cluster:
  workers:
    nodes:
      pi-1:
        platform: metal
        board: rpi_generic
        node: 10.5.0.31
```

The entry name becomes the Kubernetes node name, so it must be a lowercase DNS label. Windsor counts the entries in `nodes` that are not metal as VM workers, unless `cluster.workers.count` sets the number.

These keys apply to a metal worker. Every key except `platform` can also be set once on `cluster.workers`, which makes it the default for all workers in the pool; a value on the node wins.

| Key | Meaning |
|---|---|
| `platform` | `metal` makes the worker a physical machine. Unset keeps it a VM. |
| `node`, `endpoint` | Address Windsor uses for the Talos API. `endpoint` defaults to `node` and may carry a port, such as `10.5.0.31:50000`. |
| `board` | Image Factory overlay name for a single-board computer. |
| `install_image` | Full Talos installer image. It wins over `board`. |
| `labels` | Kubernetes node labels, written to the node's `machine.nodeLabels`. |
| `taints` | Kubernetes node taints, each with `key`, `value`, and `effect`. |
| `disk_selector` | Matches the disk Talos installs to, by fields such as `model`, `serial`, or `type`. Unset installs to the first disk Talos finds. |
| `storage` | Whether the machine contributes disks to `cluster.storage.driver`. Defaults to `true`. |
| `storage_devices` | Block devices the storage driver consumes, such as `/dev/disk/by-id/nvme-...`. |

Labels and taints on a metal worker are how you keep workloads on the right hardware. A Pi 4 that should run only workloads that tolerate it takes a taint, and the workloads that belong there carry the matching toleration.

## Storage on a metal worker

Metal workers take part in `cluster.storage.driver` through `storage` and `storage_devices`. With the default `openebs` driver, a metal worker uses its install disk for local volumes like any other worker, and neither key matters.

With `mayastor`, a worker with `storage: true` runs a Mayastor io-engine and contributes the devices in `storage_devices` as DiskPools. Windsor names each pool `<node>-<index>`, so the first device on `minisforum-1` becomes the pool `minisforum-1-0`. Such a worker needs `storage_devices`, and it needs a `disk_selector` so Talos installs to a different disk than the one Mayastor claims. Windsor rejects the configuration when either is missing. Use a persistent path under `/dev/disk/by-id/`, because a name like `/dev/sdb` can change across reboots.

A worker with `storage: false` hosts no io-engine and contributes no disks. It can still mount Mayastor volumes, because Windsor loads the `nvme_tcp` kernel module on it. Setting `storage_devices` together with `storage: false` is rejected. Set `storage: false` on machines with only an SD card, such as a Raspberry Pi.

> [!NOTE]
> Core pins the Mayastor images to `develop` builds, which are the builds that publish arm64 images. Mixed amd64 and arm64 clusters run them on both architectures.

## Example: three VM workers, two Pis, and a mini PC

The following `values.yaml` describes an Incus cluster with three VM workers, two Raspberry Pi 4 workers, and an amd64 mini PC. The Pis carry a taint and no storage. The mini PC hosts Mayastor on an NVMe drive and installs Talos to a separate SATA SSD.

```yaml
platform: incus

cluster:
  driver: talos
  storage:
    driver: mayastor
  workers:
    nodes:
      worker-1:
        node: 10.5.0.21
      worker-2:
        node: 10.5.0.22
      worker-3:
        node: 10.5.0.23
      pi-1:
        platform: metal
        board: rpi_generic
        node: 10.5.0.31
        storage: false
        labels:
          tier: edge
        taints:
          - key: tier
            value: edge
            effect: NoSchedule
      pi-2:
        platform: metal
        board: rpi_generic
        node: 10.5.0.32
        storage: false
        labels:
          tier: edge
        taints:
          - key: tier
            value: edge
            effect: NoSchedule
      minisforum-1:
        platform: metal
        node: 10.5.0.41
        disk_selector:
          model: Samsung SSD 870*
        storage_devices:
          - /dev/disk/by-id/nvme-Samsung_SSD_990_PRO_S7DNNJ0X000000
```

On an Incus network with static addresses, each VM worker is declared as `worker-1` to `worker-3` with its reserved address, and Incus creates those VMs. The entries with `platform: metal` are the physical machines. The `tier: edge` label and taint on the Pis are applied to the node by Talos at registration. The Mayastor `storage_devices` entry on `minisforum-1` produces the DiskPool `minisforum-1-0`, and `disk_selector` keeps the install on the SATA SSD.

`windsor show blueprint` renders the result. The `cluster` Terraform component lists the six workers: the VMs first, then the metal workers ordered by name length and then by name, so `pi-1` precedes `minisforum-1`. The Pi entries carry the `rpi_generic` overlay.

## Reference

- [terraform/cluster/talos](../../terraform/cluster/talos) applies the machine config to every worker, VM and metal.
- [terraform/compute/incus](../../terraform/compute/incus) creates the VM workers. It creates only the VM workers.
- [kustomize/csi](../../kustomize/csi) installs the storage driver, including the Mayastor DiskPools built from `storage_devices`.
