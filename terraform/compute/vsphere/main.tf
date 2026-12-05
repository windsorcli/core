# The vSphere Compute module creates and manages virtual machines on a VMware
# vSphere cluster. It mirrors the input/output contract of compute/hyperv and
# compute/incus so cluster/talos consumes any of them transparently.
#
# Provider credentials are env-var driven:
#   VSPHERE_SERVER               — vCenter hostname or IP
#   VSPHERE_USER                 — vCenter username (e.g. administrator@vsphere.local)
#   VSPHERE_PASSWORD             — vCenter password
#   VSPHERE_ALLOW_UNVERIFIED_SSL — "true" to skip TLS verification (self-signed certs)
#
# The module supports two VM categories on the same vSphere cluster:
#
#   Talos cluster nodes (role = "controlplane" | "worker")
#     Deployed from an OVA in var.images (reference by key in instance.image).
#     Machine secrets and per-node machineconfigs are generated inside this
#     module when cluster_endpoint is set. guestinfo.talos.config is set at VM
#     creation; Talos applies it on the vmware platform before maintenance mode.
#     Empty cluster_endpoint skips GuestInfo so cluster/talos can apply after
#     vmtoolsd reports DHCP leases.
#
#   Non-cluster VMs (any other role, or no role)
#     Any image in var.images, or a blank disk when image is empty. No
#     guestinfo config is set. These VMs appear in the `instances` output but
#     not in `controlplanes` or `workers`.
#
# Dependency chain in a vSphere blueprint:
#   compute (this module) → cluster/talos (consumes controlplanes + workers +
#                           machine_secrets + client_configuration)

# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    vsphere = {
      source  = "vmware/vsphere"
      version = "2.17.1"
    }
    talos = {
      source  = "siderolabs/talos"
      version = "0.11.0"
    }
  }
}

# Connection settings are read from VSPHERE_SERVER / VSPHERE_USER /
# VSPHERE_PASSWORD / VSPHERE_ALLOW_UNVERIFIED_SSL.

# =============================================================================
# Locals — context and inventory IDs
# =============================================================================

locals {
  context_effective = var.context_id != "" ? var.context_id : var.context

  # VM folder: use operator-supplied path (relative to the datacenter VM root),
  # or fall back to "windsor-<context>" so VMs are grouped by deployment.
  vm_folder = var.folder != "" ? var.folder : "windsor-${local.context_effective}"

  # Resource pool: operator may supply a path relative to the compute cluster.
  # When empty, use the cluster's root resource pool.
  resource_pool_id = var.resource_pool != "" ? (
    data.vsphere_resource_pool.named[0].id
  ) : data.vsphere_compute_cluster.this.resource_pool_id
}

# =============================================================================
# vSphere Inventory Data Sources
# =============================================================================

data "vsphere_datacenter" "this" {
  name = var.datacenter
}

data "vsphere_datastore" "this" {
  name          = var.datastore
  datacenter_id = data.vsphere_datacenter.this.id
}

data "vsphere_compute_cluster" "this" {
  name          = var.cluster
  datacenter_id = data.vsphere_datacenter.this.id
}

# Named resource pool — only resolved when var.resource_pool is non-empty.
data "vsphere_resource_pool" "named" {
  count         = var.resource_pool != "" ? 1 : 0
  name          = "${var.cluster}/Resources/${var.resource_pool}"
  datacenter_id = data.vsphere_datacenter.this.id
}

data "vsphere_network" "this" {
  name          = var.network
  datacenter_id = data.vsphere_datacenter.this.id
}

# The vsphere_host data source resolves the ESXi host the provider pins OVF
# deployments to (host_system_id is mandatory for remote OVF, even with DRS).
# An empty var.host_system selects the sole host in the datacenter.
data "vsphere_host" "this" {
  name          = var.host_system != "" ? var.host_system : null
  datacenter_id = data.vsphere_datacenter.this.id
}

# =============================================================================
# Cluster Identity & Per-node Machineconfigs
# =============================================================================

locals {
  has_cluster_nodes = length([
    for k, v in local.instances_by_name : k
    if v.role == "controlplane" || v.role == "worker"
  ]) > 0

  # Empty cluster_endpoint skips the GuestInfo bake (DHCP).
  bake_machineconfig = local.has_cluster_nodes && var.cluster_endpoint != ""

  controlplane_nodes = {
    for k, v in local.instances_by_name : k => v
    if v.role == "controlplane"
  }

  worker_nodes = {
    for k, v in local.instances_by_name : k => v
    if v.role == "worker"
  }

  # Shared control-plane VIP: the cluster_endpoint host when it is an IPv4 address no control plane uses.
  cluster_endpoint_host = try(regex("^https://([^:/]+)", var.cluster_endpoint)[0], "")
  vip                   = var.controlplane_vip && can(cidrhost("${local.cluster_endpoint_host}/32", 0)) && !contains([for v in local.controlplane_nodes : v.ipv4 if v.ipv4 != null], local.cluster_endpoint_host) ? local.cluster_endpoint_host : ""
  vip_patch = local.vip != "" ? yamlencode({
    machine = { network = { interfaces = [{ deviceSelector = { physical = true }, vip = { ip = local.vip } }] } }
  }) : ""
}

locals {
  # kubelet extraMounts on each volume's path, the part after ':' in host:dest.
  controlplane_extra_mounts       = [for v in var.controlplane_volumes : { source = length(split(":", v)) > 1 ? split(":", v)[1] : v, destination = length(split(":", v)) > 1 ? split(":", v)[1] : v, type = "bind", options = ["rbind", "rw"] }]
  worker_extra_mounts             = [for v in var.worker_volumes : { source = length(split(":", v)) > 1 ? split(":", v)[1] : v, destination = length(split(":", v)) > 1 ? split(":", v)[1] : v, type = "bind", options = ["rbind", "rw"] }]
  controlplane_extra_mounts_patch = length(var.controlplane_volumes) > 0 ? yamlencode({ machine = { kubelet = { extraMounts = local.controlplane_extra_mounts } } }) : ""
  worker_extra_mounts_patch       = length(var.worker_volumes) > 0 ? yamlencode({ machine = { kubelet = { extraMounts = local.worker_extra_mounts } } }) : ""

  # UserVolumeConfig documents for the pool-level disks.
  controlplane_block_docs = [for i, d in var.controlplane_disks :
    try(d.device, "") != "" ? yamlencode({
      apiVersion = "v1alpha1", kind = "UserVolumeConfig", name = try(d.name, "disk-${i}"),
      volumeType = "disk", provisioning = { diskSelector = { match = "disk.dev_path == '${d.device}'" } }
      }) : yamlencode({
      apiVersion   = "v1alpha1", kind = "UserVolumeConfig", name = try(d.name, "disk-${i}"),
      provisioning = { diskSelector = { match = try(d.selector, "") != "" ? d.selector : "!system_disk && disk.size == ${d.size}u * GB" } },
      filesystem   = { type = "xfs" }
    })
    if try(d.device, "") != "" || try(d.selector, "") != "" || try(d.size, null) != null
  ]
  worker_block_docs = [for i, d in var.worker_disks :
    try(d.device, "") != "" ? yamlencode({
      apiVersion = "v1alpha1", kind = "UserVolumeConfig", name = try(d.name, "disk-${i}"),
      volumeType = "disk", provisioning = { diskSelector = { match = "disk.dev_path == '${d.device}'" } }
      }) : yamlencode({
      apiVersion   = "v1alpha1", kind = "UserVolumeConfig", name = try(d.name, "disk-${i}"),
      provisioning = { diskSelector = { match = try(d.selector, "") != "" ? d.selector : "!system_disk && disk.size == ${d.size}u * GB" } },
      filesystem   = { type = "xfs" }
    })
    if try(d.device, "") != "" || try(d.selector, "") != "" || try(d.size, null) != null
  ]
}

locals {
  # var.talos_version as major * 10^6 + minor * 10^3 + patch.
  talos_version_number = try(sum([for i, p in split(".", var.talos_version) : tonumber(p) * pow(1000, 2 - i)]), 0)
}

# The talos_machine_secrets is the cluster PKI and bootstrap tokens.
# It keeps the Talos version it was created with and rejects a lower var.talos_version.
resource "talos_machine_secrets" "this" {
  count         = local.bake_machineconfig ? 1 : 0
  talos_version = "v${var.talos_version}"

  lifecycle {
    ignore_changes = [talos_version]

    postcondition {
      condition     = local.talos_version_number >= sum([for i, p in slice(concat(split(".", trimprefix(self.talos_version, "v")), ["0", "0"]), 0, 3) : tonumber(p) * pow(1000, 2 - i)])
      error_message = "talos_version ${var.talos_version} is lower than ${trimprefix(self.talos_version, "v")}, the version the cluster secrets were created with. Downgrading Talos is not supported."
    }
  }
}

data "talos_machine_configuration" "controlplane" {
  for_each = local.bake_machineconfig ? local.controlplane_nodes : {}

  cluster_name       = var.cluster_name
  cluster_endpoint   = var.cluster_endpoint
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.this[0].machine_secrets
  talos_version      = "v${var.talos_version}"
  kubernetes_version = trimprefix(var.kubernetes_version, "v")

  config_patches = compact(concat([
    var.common_config_patches,
    lookup(var.per_node_config_patches, each.key, null),
    local.vip_patch,
    local.controlplane_extra_mounts_patch,
  ], local.controlplane_block_docs, [var.controlplane_config_patches]))

  lifecycle {
    precondition {
      condition     = !var.controlplane_vip || local.vip != ""
      error_message = "controlplane_vip needs a cluster_endpoint host that is an IPv4 address no control plane uses."
    }
  }
}

data "talos_machine_configuration" "worker" {
  for_each = local.bake_machineconfig ? local.worker_nodes : {}

  cluster_name       = var.cluster_name
  cluster_endpoint   = var.cluster_endpoint
  machine_type       = "worker"
  machine_secrets    = talos_machine_secrets.this[0].machine_secrets
  talos_version      = "v${var.talos_version}"
  kubernetes_version = trimprefix(var.kubernetes_version, "v")

  config_patches = compact(concat([
    var.common_config_patches,
    lookup(var.per_node_config_patches, each.key, null),
    local.worker_extra_mounts_patch,
  ], local.worker_block_docs, [var.worker_config_patches]))
}

locals {
  guestinfo_configs = merge(
    { for k, v in data.talos_machine_configuration.controlplane : k => base64encode(v.machine_configuration) },
    { for k, v in data.talos_machine_configuration.worker : k => base64encode(v.machine_configuration) },
  )
}

# =============================================================================
# Instance Expansion
# =============================================================================

locals {
  expanded_instances = flatten([
    for instance in var.instances : [
      for i in range(instance.count) : {
        name           = instance.count > 1 ? "${instance.name}-${i + 1}" : instance.name
        role           = instance.role
        image          = instance.image
        cpu            = instance.cpu
        memory         = instance.memory
        root_disk_size = instance.root_disk_size
        ipv4 = instance.ipv4 != null && instance.count > 1 ? format("%s.%s",
          join(".", slice(split(".", split("/", instance.ipv4)[0]), 0, 3)),
          tostring(tonumber(split(".", split("/", instance.ipv4)[0])[3]) + i)
        ) : (instance.ipv4 != null ? split("/", instance.ipv4)[0] : null)
        notes = instance.notes
        index = i
      }
    ]
  ])

  instances_by_name = { for inst in local.expanded_instances : inst.name => inst }

  # Wait on guest.net per DHCP cluster VM (no static ipv4).
  wait_for_guest_net = {
    for k, v in local.instances_by_name : k =>
    v.ipv4 == null && v.role != null && contains(["controlplane", "worker"], v.role)
  }

  # Resolve image key → OVA URL. Blank or absent image key means no OVF deploy.
  instance_image_urls = {
    for k, v in local.instances_by_name : k => (
      v.image != null && v.image != "" && contains(keys(var.images), v.image)
      ? var.images[v.image].url
      : null
    )
  }
}

# =============================================================================
# VM Resources
# =============================================================================
#
# ovf_deploy is a dynamic block: it fires only when the instance declares an
# image key that resolves to a URL in var.images. Non-Talos VMs with no image
# (or an image referencing a non-OVA artifact) get a blank disk instead.
#
# extra_config seeds the Talos machineconfig at VM creation only when the role
# is controlplane or worker AND a config exists in local.guestinfo_configs.
# The map is generated inside this module from talos_machine_configuration
# data sources. Non-cluster VMs receive an empty extra_config map.
#
# lifecycle.ignore_changes holds ovf_deploy, guest_id, firmware, disk, and
# extra_config at their create-time values.

# The vsphere_folder groups this deployment's VMs. Created only when var.folder
# is empty (the default "windsor-<context>" path); an operator-supplied folder
# is assumed to already exist and is left unmanaged.
resource "vsphere_folder" "vm" {
  count = var.folder == "" ? 1 : 0

  path          = local.vm_folder
  type          = "vm"
  datacenter_id = data.vsphere_datacenter.this.id
}

resource "vsphere_virtual_machine" "instances" {
  for_each   = local.instances_by_name
  depends_on = [vsphere_folder.vm]

  name             = "${each.value.name}${var.name_suffix}"
  resource_pool_id = local.resource_pool_id
  datastore_id     = data.vsphere_datastore.this.id
  host_system_id   = data.vsphere_host.this.id
  datacenter_id    = data.vsphere_datacenter.this.id
  folder           = local.vm_folder

  num_cpus   = each.value.cpu
  memory     = each.value.memory * 1024
  annotation = join("\n", compact([each.value.notes, "windsorcli.dev/context-id: ${local.context_effective}", "windsorcli.dev/managed-by: windsor"]))

  network_interface {
    network_id   = data.vsphere_network.this.id
    adapter_type = "vmxnet3"
    ovf_mapping  = "VM Network"
  }

  disk {
    label            = "disk0"
    size             = each.value.root_disk_size
    thin_provisioned = true
    eagerly_scrub    = false
  }

  # OVF deployment — only when this instance references a known image.
  dynamic "ovf_deploy" {
    for_each = local.instance_image_urls[each.key] != null ? [1] : []
    content {
      remote_ovf_url    = local.instance_image_urls[each.key]
      disk_provisioning = "thin"
      ovf_network_map = {
        "VM Network" = data.vsphere_network.this.id
      }
    }
  }

  # Machineconfig via VMware GuestInfo — Talos cluster nodes only.
  # The base64-encoded config is generated inside this module via
  # local.guestinfo_configs. guestinfo.talos.config.base64 = "true" instructs
  # Talos to decode before applying. Non-cluster VMs receive an empty map.
  extra_config = contains(["controlplane", "worker"], each.value.role != null ? each.value.role : "") && lookup(local.guestinfo_configs, each.key, null) != null ? {
    "guestinfo.talos.config"        = local.guestinfo_configs[each.key]
    "guestinfo.talos.config.base64" = "true"
  } : {}

  wait_for_guest_ip_timeout   = -1
  wait_for_guest_net_timeout  = local.wait_for_guest_net[each.key] ? 10 : -1
  wait_for_guest_net_routable = false

  lifecycle {
    ignore_changes = [
      ovf_deploy,
      guest_id,
      firmware,
      disk,
      extra_config,
    ]
  }
}

# The terraform_data holds the control-plane VM IDs that trigger replacement of the anti-affinity rule.
resource "terraform_data" "controlplane_ids" {
  count = length(local.controlplane_nodes) > 1 ? 1 : 0

  input = [for k in sort(keys(local.controlplane_nodes)) : vsphere_virtual_machine.instances[k].id]
}

# The vsphere_compute_cluster_vm_anti_affinity_rule asks DRS to run each control-plane VM on a separate host.
resource "vsphere_compute_cluster_vm_anti_affinity_rule" "controlplane" {
  count = length(local.controlplane_nodes) > 1 ? 1 : 0

  name                = "windsor-${local.context_effective}-controlplane"
  compute_cluster_id  = data.vsphere_compute_cluster.this.id
  virtual_machine_ids = terraform_data.controlplane_ids[0].output
  mandatory           = false

  lifecycle {
    replace_triggered_by = [terraform_data.controlplane_ids]
  }
}

# =============================================================================
# IP Derivation
# =============================================================================
#
# Prefer vmtoolsd guest IP; fall back to the declared static ipv4.

locals {
  instance_ips = {
    for k, v in vsphere_virtual_machine.instances : k => (
      length([
        for ip in v.guest_ip_addresses : ip
        if !can(regex(":", ip)) && ip != "127.0.0.1"
      ]) > 0
      ? [for ip in v.guest_ip_addresses : ip if !can(regex(":", ip)) && ip != "127.0.0.1"][0]
      : local.instances_by_name[k].ipv4
    )
  }

  instance_ipv6s = {
    for k, v in vsphere_virtual_machine.instances : k => (
      try([for ip in v.guest_ip_addresses : ip if can(regex(":", ip)) && !startswith(ip, "fe80:")][0], null)
    )
  }

  instances_output = [
    for k, v in vsphere_virtual_machine.instances : {
      name     = v.name
      hostname = k
      ipv4     = local.instance_ips[k]
      ipv6     = local.instance_ipv6s[k]
      status   = v.power_state
      type     = "virtual-machine"
      image    = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
      role     = local.instances_by_name[k].role
    }
  ]

  controlplanes_output = [
    for k, v in vsphere_virtual_machine.instances : {
      hostname = k
      endpoint = local.instance_ips[k] != null ? "${local.instance_ips[k]}:50000" : null
      node     = local.instance_ips[k]
      name     = v.name
      ipv4     = local.instance_ips[k]
      ipv6     = local.instance_ipv6s[k]
      status   = v.power_state
      type     = "virtual-machine"
      image    = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
    }
    if local.instances_by_name[k].role == "controlplane" && local.instance_ips[k] != null
  ]

  workers_output = [
    for k, v in vsphere_virtual_machine.instances : {
      hostname = k
      endpoint = local.instance_ips[k] != null ? "${local.instance_ips[k]}:50000" : null
      node     = local.instance_ips[k]
      name     = v.name
      ipv4     = local.instance_ips[k]
      ipv6     = local.instance_ipv6s[k]
      status   = v.power_state
      type     = "virtual-machine"
      image    = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
    }
    if local.instances_by_name[k].role == "worker" && local.instance_ips[k] != null
  ]
}
