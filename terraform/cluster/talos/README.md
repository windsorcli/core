---
title: Talos
description: Self-hosted Kubernetes control plane via the Talos API.
---

Self-hosted Kubernetes control plane via the Talos API. Provisioning is
fully Terraform-driven through the Talos provider — no operator-side
`talosctl` calls. Nodes come up unprovisioned from `compute/<driver>`,
then `talos_machine_configuration_apply` pushes machine configs,
`talos_machine_bootstrap` initiates etcd election on the first control
plane, and `talos_cluster_kubeconfig` retrieves the kubeconfig once the
cluster is healthy. `extensions/` builds the Talos image with the
required system extensions.

## Supported versions

`versions.json` has the oldest and the newest Kubernetes minor that each
Talos minor supports. A plan fails when the file has no entry for the
minor of `talos_version`, or when `kubernetes_version` is outside the
range of that entry. The error gives the supported versions.

`task talos:versions` writes the file from the version limits in the Talos
source. Run it in the PR that changes the Talos minor. CI fails when the
file differs from the output of the task.

## Supplied secrets

The module generates the cluster secrets unless the caller sets
`machine_secrets` and `client_configuration`. `compute/hyperv` and
`compute/vsphere` keep the secrets in their own state and supply them.
Supplied secrets skip the config apply unless
`skip_machine_config_apply` is `false`. A node that already holds a
config takes the rendered one through the Talos API.

A plan does not see that `talosctl reset` removed the config of a node. The
node waits in maintenance mode, and the next apply changes nothing. To send
the config again, replace the config apply of that node with `terraform apply
-replace`. For the first worker, the address in this module is
`module.workers[0].talos_machine_configuration_apply.this[0]`.

## Metal workers

On `incus`, `proxmox`, `vsphere`, `hyperv`, and `nutanix`, an entry in `cluster.workers.nodes` with `platform: metal` is a physical machine that joins beside the VM workers. Windsor does not create it. Boot the machine into Talos, give it a reserved address, and set `node` or `endpoint` so Windsor can apply the machine config. Control planes are always VMs.

| `values.yaml` key | Meaning |
|---|---|
| `platform` | `metal` marks the worker as a physical machine. |
| `node`, `endpoint` | Address of the Talos API. `endpoint` defaults to `node` and may carry a port. |
| `board` | Image Factory overlay for a single-board computer: `rpi_generic` for a Raspberry Pi 4, `rpi_5` for a Pi 5. Unset uses the stock metal installer. |
| `install_image` | Full installer image. Wins over `board`. |
| `labels`, `taints` | Written to the node's `machine.nodeLabels` and `machine.nodeTaints`. |
| `disk_selector` | Picks the install disk by `model`, `serial`, or `type`. |
| `storage` | Whether the worker contributes disks to `storage.driver`. Defaults to `true`. |
| `storage_devices` | Block devices Mayastor consumes, as `/dev/disk/by-id/...` paths. |

Every key except `platform` can also be set on `cluster.workers` as a pool default. `cluster.workers.platform: metal` makes every entry metal.

With `storage.driver: mayastor`, a worker with `storage: true` runs an io-engine and creates one DiskPool per device, named `<node>-<index>`. It MUST set `storage_devices` and `disk_selector`, so Talos installs to a disk Mayastor does not claim. A worker with `storage: false` hosts no io-engine and can still mount volumes. Set it on machines with only an SD card, such as a Raspberry Pi.

On Incus with static addresses, each VM worker MUST be declared as `worker-1` to `worker-N` with a `node` address. Metal workers sort after the VM workers by name length, then by name.

```yaml
storage:
  driver: mayastor
cluster:
  workers:
    nodes:
      worker-1: { node: 10.5.0.21 }
      worker-2: { node: 10.5.0.22 }
      worker-3: { node: 10.5.0.23 }
      pi-1:
        platform: metal
        board: rpi_generic
        node: 10.5.0.31
        storage: false
        taints: [{ key: tier, value: edge, effect: NoSchedule }]
      minisforum-1:
        platform: metal
        node: 10.5.0.41
        disk_selector: { model: "Samsung SSD 870*" }
        storage_devices: [/dev/disk/by-id/nvme-Samsung_SSD_990_PRO_S7DNNJ0X000000]
```

## Node registry

`cluster.registry.enabled: true` in `values.yaml` runs a [Zot](https://zotregistry.dev) registry on port 5000 of each control plane, as a static pod with a certificate from the `pki` CA. Every node trusts these registries. Each control plane has its own copy of the data, in `/var/lib/windsor/registry/data` unless `registry_data_volume` is set.

Each node pulls every image from these registries. A control plane asks its own registry first and then the other control planes, and a worker asks the control planes in order. A node then asks the endpoints in `registry_mirrors`, and it does not fall back to the registry that the image name gives. An image has the same path as in its own registry, so `ghcr.io/siderolabs/kubelet` is at `siderolabs/kubelet`.

On a Docker or Incus workstation, the facet sets `registry_mirrors` to the pull-through caches of the workstation. An image from a registry without a cache must be in the registry on the control planes. On every other platform the nodes ask only the control planes. A new node cannot start etcd or the kubelet from a registry that does not run yet, so their images must already be on the node, or `registry_mirrors` must name another registry that has them. A context that also sets an `endpoint` in `registries` is rejected, except on a workstation when the endpoint is in the workstation domain.

Any machine that reaches port 5000 can pull without a login. A push needs the user `windsor` and the `registry_password` output of this module. The nodes hold only the bcrypt hash of the password.

With `registry_data_volume`, each control plane keeps the data on its own 10 GB volume, `windsor-registry`, so a full registry cannot fill the disk that etcd uses. Outside platform `docker`, the facet sets it and adds the two volume documents to `controlplane_config_patches`: `windsor-registry`, and a limit on `EPHEMERAL` that leaves room for it. A caller without the facet must pass both documents. Talos creates the volume when it installs the node. A node installed without the volume cannot start the registry, so the module rejects `registry_data_volume` on a cluster that was first applied without it. Destroy the cluster and install it again to turn the registry on. To change the size, patch the `UserVolumeConfig` named `windsor-registry` and the `maxSize` of the `EPHEMERAL` `VolumeConfig` in `cluster.controlplanes.config_patches`.

The module also rejects a cluster that has the volume when its Terraform state does not record it, as with a cluster first applied from `main` before v0.10.0. Run `talosctl get volumestatus u-windsor-registry` against each control plane. Only when the volume is `ready` on all of them, remove the entry from the state in `.windsor/contexts/<context>/terraform/cluster`:

```bash
windsor exec -- terraform state rm module.main.terraform_data.endpoint_check
```

The next `windsor apply terraform cluster` creates the entry again with the volume recorded. The entry is not a real resource, so the nodes do not change.

The registry configuration is in `machine.files`. Talos 1.14 and newer write these files only at boot and do not restart the node when they change. The first install writes them before the registry starts. After a later change, such as a new certificate, restart the control planes yourself.

Restart one control plane at a time. The second command ends when etcd on the node is healthy again:

```bash
windsor exec -- talosctl reboot --wait=false --nodes <node> --endpoints <node>
```

```bash
windsor check node-health --nodes <node> --wait-for-reboot --skip-services dashboard
```

With a single control plane, the cluster API is unavailable during the restart.

When Terraform replaces a registry certificate, the first apply can stop with `Provider produced inconsistent final plan`, before it changes a node. Apply again to send the new certificate.

Before 1.14, Talos itself restarts a control plane when the registry configuration changes. The first one restarts alone, but the others can restart at the same time. A cluster with three control planes can then lose etcd quorum, and the cluster API is unavailable until one of them is back. Change the setting in a maintenance window.

Workers do not restart. A change of `registry_mirrors` or of the list of control planes only changes the mirrors, which needs no restart. Turning the setting off leaves the data on the disk.

Outside platform `docker`, the setting also turns on the [Talos image cache](https://www.talos.dev/latest/talos-guides/configuration/image-cache/) on every node, on a 2 GB `IMAGECACHE` partition of the system disk. Talos creates the partition when it installs the node, so turn the setting on before the first install. An installed node has no free space for it: its `IMAGECACHE` volume reports `failed` and the node runs without a cache. To change the size, add a `VolumeConfig` document named `IMAGECACHE` to `cluster.controlplanes.config_patches` and `cluster.workers.config_patches`.

A node with the image cache MUST NOT install from a Talos ISO that has no `imagecache` directory, such as an ISO from `factory.talos.dev`. Talos waits for the copy of the cache, and the install does not end.

The facet rejects the setting on Hyper-V, where a new node has no source for its etcd and kubelet images.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_local"></a> [local](#requirement\_local) | 2.9.1 |
| <a name="requirement_random"></a> [random](#requirement\_random) | 3.9.1 |
| <a name="requirement_talos"></a> [talos](#requirement\_talos) | 0.11.0 |
| <a name="requirement_tls"></a> [tls](#requirement\_tls) | 4.4.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_local"></a> [local](#provider\_local) | 2.9.1 |
| <a name="provider_random"></a> [random](#provider\_random) | 3.9.1 |
| <a name="provider_talos"></a> [talos](#provider\_talos) | 0.11.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |
| <a name="provider_tls"></a> [tls](#provider\_tls) | 4.4.2 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| <a name="module_controlplane_bootstrap"></a> [controlplane\_bootstrap](#module\_controlplane\_bootstrap) | ./modules/machine | n/a |
| <a name="module_controlplanes"></a> [controlplanes](#module\_controlplanes) | ./modules/machine | n/a |
| <a name="module_workers"></a> [workers](#module\_workers) | ./modules/machine | n/a |

## Resources

| Name | Type |
|------|------|
| [local_sensitive_file.talosconfig](https://registry.terraform.io/providers/hashicorp/local/2.9.1/docs/resources/sensitive_file) | resource |
| [random_password.registry](https://registry.terraform.io/providers/hashicorp/random/3.9.1/docs/resources/password) | resource |
| [talos_image_factory_schematic.overlay](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/image_factory_schematic) | resource |
| [talos_machine_secrets.this](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/machine_secrets) | resource |
| [terraform_data.apiserver_ready](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.bootstrap_manifests](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.endpoint_check](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.upgrade_bootstrap](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.upgrade_controlplane](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.upgrade_worker](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [tls_cert_request.registry](https://registry.terraform.io/providers/hashicorp/tls/4.4.2/docs/resources/cert_request) | resource |
| [tls_locally_signed_cert.registry](https://registry.terraform.io/providers/hashicorp/tls/4.4.2/docs/resources/locally_signed_cert) | resource |
| [tls_private_key.registry](https://registry.terraform.io/providers/hashicorp/tls/4.4.2/docs/resources/private_key) | resource |
| [talos_client_configuration.this](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/data-sources/client_configuration) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_client_configuration"></a> [client\_configuration](#input\_client\_configuration) | Pre-generated Talos client\_configuration (output of an upstream cluster/talos-secrets module). When null (default), cluster/talos derives it from the locally-generated talos\_machine\_secrets. Must be supplied together with machine\_secrets. | `any` | `null` | no |
| <a name="input_cluster_endpoint"></a> [cluster\_endpoint](#input\_cluster\_endpoint) | The external controlplane API endpoint (https://host:6443). If empty, derived from first controlplane's endpoint (Talos host:port → https://host:6443). | `string` | `"https://localhost:6443"` | no |
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | The name of the cluster. | `string` | `"talos"` | no |
| <a name="input_common_config_patches"></a> [common\_config\_patches](#input\_common\_config\_patches) | A YAML string of common config patches to apply. Can be an empty string, valid YAML, or several YAML documents separated by --- lines. | `string` | `""` | no |
| <a name="input_context_path"></a> [context\_path](#input\_context\_path) | The path to the context folder, where kubeconfig and talosconfig are stored | `string` | `""` | no |
| <a name="input_controlplane_config_patches"></a> [controlplane\_config\_patches](#input\_controlplane\_config\_patches) | A YAML string of controlplane config patches, applied after common\_config\_patches and the module's own patches, so they win wherever both set the same key. Can be an empty string, valid YAML, or several YAML documents separated by --- lines. | `string` | `""` | no |
| <a name="input_controlplane_volumes"></a> [controlplane\_volumes](#input\_controlplane\_volumes) | Raw volume strings (path or host:dest). Talos extraMounts use the path (part after ':' if present). | `list(string)` | `[]` | no |
| <a name="input_controlplanes"></a> [controlplanes](#input\_controlplanes) | A list of machine configuration details for control planes. endpoint defaults to node. platform replaces var.platform for the node. network\_patch applies before the role patches, and config\_patches applies after them. | <pre>list(object({<br/>    hostname = optional(string)<br/>    endpoint = optional(string)<br/>    node     = string<br/>    disks = optional(list(object({<br/>      name     = optional(string)<br/>      size     = optional(number)<br/>      selector = optional(string)<br/>      device   = optional(string)<br/>    })), [])<br/>    disk_selector = optional(object({<br/>      busPath  = optional(string)<br/>      modalias = optional(string)<br/>      model    = optional(string)<br/>      name     = optional(string)<br/>      serial   = optional(string)<br/>      size     = optional(string)<br/>      type     = optional(string)<br/>      uuid     = optional(string)<br/>      wwid     = optional(string)<br/>    }))<br/>    wipe_disk         = optional(bool, true)<br/>    extra_kernel_args = optional(list(string), [])<br/>    install_image     = optional(string)<br/>    platform          = optional(string)<br/>    overlay = optional(object({<br/>      name  = string<br/>      image = string<br/>    }))<br/>    network_patch  = optional(string, "")<br/>    config_patches = optional(string, "")<br/>    instance_id    = optional(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_kubernetes_version"></a> [kubernetes\_version](#input\_kubernetes\_version) | The kubernetes version to deploy, with or without a leading v. The v form is the tag of the Kubernetes images. | `string` | `"v1.37.4"` | no |
| <a name="input_machine_secrets"></a> [machine\_secrets](#input\_machine\_secrets) | Pre-generated Talos machine\_secrets (output of an upstream cluster/talos-secrets module). When null (default), cluster/talos generates its own. Must be supplied together with client\_configuration. | `any` | `null` | no |
| <a name="input_platform"></a> [platform](#input\_platform) | Talos platform of the nodes, which picks the Image Factory installer for a node without install\_image or overlay. | `string` | `"metal"` | no |
| <a name="input_powercycle_reboot"></a> [powercycle\_reboot](#input\_powercycle\_reboot) | Use a full ACPI power-cycle reboot instead of kexec during the node upgrade. | `bool` | `false` | no |
| <a name="input_registry_ca_cert"></a> [registry\_ca\_cert](#input\_registry\_ca\_cert) | PEM-encoded CA certificate chain that signs the registry certificates. Required with registry\_enabled. | `string` | `""` | no |
| <a name="input_registry_ca_key"></a> [registry\_ca\_key](#input\_registry\_ca\_key) | PEM-encoded private key of registry\_ca\_cert. Required with registry\_enabled. | `string` | `""` | no |
| <a name="input_registry_data_volume"></a> [registry\_data\_volume](#input\_registry\_data\_volume) | Keep the registry data on the windsor-registry volume, which the control-plane machine config MUST declare. Talos creates it when it installs the node, so the module rejects a change to true after the first apply. Needs registry\_enabled and a node that is not a container. | `bool` | `false` | no |
| <a name="input_registry_enabled"></a> [registry\_enabled](#input\_registry\_enabled) | Run a registry on port 5000 of each control plane, which every node trusts and pulls its images from. A change takes effect when each control plane restarts. | `bool` | `false` | no |
| <a name="input_registry_image"></a> [registry\_image](#input\_registry\_image) | Image of the registry on the control planes. Required with registry\_enabled. | `string` | `""` | no |
| <a name="input_registry_mirrors"></a> [registry\_mirrors](#input\_registry\_mirrors) | Endpoint URLs that every node asks after the registries on the control planes, by image registry. The * entry covers each image registry without its own entry. Used only with registry\_enabled. | `map(list(string))` | `{}` | no |
| <a name="input_skip_machine_config_apply"></a> [skip\_machine\_config\_apply](#input\_skip\_machine\_config\_apply) | Skip talos\_machine\_configuration\_apply because the machineconfig reached the nodes out of band. Null (default) infers it from machine\_secrets being supplied. | `bool` | `null` | no |
| <a name="input_talos_node_image"></a> [talos\_node\_image](#input\_talos\_node\_image) | Literal Talos node image reference used to pin the image for mirror hydration. | `string` | `"ghcr.io/siderolabs/talos:v1.14.7"` | no |
| <a name="input_talos_schematic_id"></a> [talos\_schematic\_id](#input\_talos\_schematic\_id) | Image Factory schematic ID of the platform installer. Null uses the stock schematic with no extensions. | `string` | `null` | no |
| <a name="input_talos_version"></a> [talos\_version](#input\_talos\_version) | The talos version to deploy. Must match the node image tag (e.g. 1.12.1 for ghcr.io/siderolabs/talos:v1.12.1). | `string` | `"1.14.8"` | no |
| <a name="input_upgrade_nodes"></a> [upgrade\_nodes](#input\_upgrade\_nodes) | Upgrade each node in place to the installer image for talos\_version when its running version differs. Set false when cluster/talos/extensions owns the upgrade. | `bool` | `true` | no |
| <a name="input_upgrade_offline_timeout"></a> [upgrade\_offline\_timeout](#input\_upgrade\_offline\_timeout) | Timeout for a node to confirm it rebooted after the upgrade request, as a Go duration. Empty uses the windsor default. | `string` | `""` | no |
| <a name="input_upgrade_timeout"></a> [upgrade\_timeout](#input\_upgrade\_timeout) | Timeout for each node's upgrade, as a Go duration such as 15m or 1h30m. Applies per node, including the reboot wait. | `string` | `"15m"` | no |
| <a name="input_vip_interface"></a> [vip\_interface](#input\_vip\_interface) | Talos machine.network.interfaces entry, without vip, that carries the control-plane VIP. When set, the cluster\_endpoint host becomes the shared VIP and MUST be an IPv4 address no control plane uses. | `any` | `null` | no |
| <a name="input_volume_quota"></a> [volume\_quota](#input\_volume\_quota) | Mount the XFS filesystem volumes made from node disks with project quotas. | `bool` | `false` | no |
| <a name="input_worker_config_patches"></a> [worker\_config\_patches](#input\_worker\_config\_patches) | A YAML string of worker config patches, applied after common\_config\_patches and the module's own patches, so they win wherever both set the same key. Can be an empty string, valid YAML, or several YAML documents separated by --- lines. | `string` | `""` | no |
| <a name="input_worker_volumes"></a> [worker\_volumes](#input\_worker\_volumes) | Raw volume strings (path or host:dest). Talos extraMounts use the path (part after ':' if present). | `list(string)` | `[]` | no |
| <a name="input_workers"></a> [workers](#input\_workers) | A list of machine configuration details. endpoint defaults to node. platform replaces var.platform for the node. network\_patch applies before the role patches, and config\_patches applies after them. | <pre>list(object({<br/>    hostname = optional(string)<br/>    endpoint = optional(string)<br/>    node     = string<br/>    disks = optional(list(object({<br/>      name     = optional(string)<br/>      size     = optional(number)<br/>      selector = optional(string)<br/>      device   = optional(string)<br/>    })), [])<br/>    disk_selector = optional(object({<br/>      busPath  = optional(string)<br/>      modalias = optional(string)<br/>      model    = optional(string)<br/>      name     = optional(string)<br/>      serial   = optional(string)<br/>      size     = optional(string)<br/>      type     = optional(string)<br/>      uuid     = optional(string)<br/>      wwid     = optional(string)<br/>    }))<br/>    wipe_disk         = optional(bool, true)<br/>    extra_kernel_args = optional(list(string), [])<br/>    install_image     = optional(string)<br/>    platform          = optional(string)<br/>    overlay = optional(object({<br/>      name  = string<br/>      image = string<br/>    }))<br/>    network_patch  = optional(string, "")<br/>    config_patches = optional(string, "")<br/>    instance_id    = optional(string)<br/>  }))</pre> | `[]` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_registry_password"></a> [registry\_password](#output\_registry\_password) | Password of the windsor user, which can push to the registry on the control planes. Null without registry\_enabled. |
<!-- END_TF_DOCS -->
