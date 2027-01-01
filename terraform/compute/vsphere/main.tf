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
#     guestinfo.metadata is set at VM creation with the node's hostname and
#     address. Talos reads it on the vmware platform and waits in maintenance
#     mode for cluster/talos, which applies the machineconfig. The machine
#     secrets are generated inside this module unless generate_machine_secrets
#     is false.
#
#   Non-cluster VMs (any other role, or no role)
#     Any image in var.images, or a blank disk when image is empty. No
#     guestinfo metadata is set. These VMs appear in the `instances` output but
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
# Cluster Identity
# =============================================================================

locals {
  # var.talos_version as major * 10^6 + minor * 10^3 + patch.
  talos_version_number = try(sum([for i, p in split(".", var.talos_version) : tonumber(p) * pow(1000, 2 - i)]), 0)
}

# The talos_machine_secrets is the cluster PKI and bootstrap tokens that cluster/talos renders the machine configs with.
# It keeps the Talos version it was created with and rejects a lower var.talos_version.
resource "talos_machine_secrets" "this" {
  count         = var.generate_machine_secrets && length(local.cluster_nodes) > 0 ? 1 : 0
  talos_version = "v${var.talos_version}"

  lifecycle {
    ignore_changes = [talos_version]

    postcondition {
      condition     = local.talos_version_number >= try(sum([for i, p in split(".", trimprefix(self.talos_version, "v")) : tonumber(p) * pow(1000, 2 - i)]), 0)
      error_message = "talos_version ${var.talos_version} is lower than ${trimprefix(self.talos_version, "v")}, the version the cluster secrets were created with. Downgrading Talos is not supported."
    }
  }
}

# =============================================================================
# Node Network
# =============================================================================

locals {
  # The controlplane and worker instances.
  cluster_nodes      = { for k, v in local.instances_by_name : k => v if v.role == "controlplane" || v.role == "worker" }
  controlplane_nodes = { for k, v in local.cluster_nodes : k => v if v.role == "controlplane" }

  network_prefix_length = tonumber(split("/", var.network_cidr)[1])

  # Talos guestinfo metadata per cluster node. A node without ipv4 uses DHCP. The Talos vmware image names the NIC eth0.
  node_metadata = {
    for k, v in local.cluster_nodes : k => yamlencode({
      "instance-id"    = k
      "local-hostname" = k
      network = {
        version = 2
        ethernets = {
          eth0 = merge(
            { nameservers = { addresses = var.network_nameservers } },
            v.ipv4 == null ? { dhcp4 = true } : null,
            v.ipv4 != null ? { addresses = ["${v.ipv4}/${local.network_prefix_length}"], gateway4 = var.network_gateway } : null,
          )
        }
      }
    })
  }

  # Per-node address patch for cluster/talos to apply.
  node_network_patches = {
    for k, v in local.cluster_nodes : k => v.ipv4 == null ? yamlencode({
      machine = {
        network = merge(
          { interfaces = [{ deviceSelector = { physical = true }, dhcp = true }] },
          length(var.network_nameservers) > 0 ? { nameservers = var.network_nameservers } : {}
        )
      }
      }) : yamlencode({
      machine = {
        network = {
          interfaces = [{
            deviceSelector = { physical = true }
            dhcp           = false
            addresses      = ["${v.ipv4}/${local.network_prefix_length}"]
            routes         = [{ network = "0.0.0.0/0", gateway = var.network_gateway }]
          }]
          nameservers = var.network_nameservers
        }
      }
    })
  }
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
  wait_for_guest_net = { for k, v in local.instances_by_name : k => v.ipv4 == null && contains(keys(local.cluster_nodes), k) }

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
# extra_config holds the Talos guestinfo metadata of a cluster node. Other VMs
# get an empty map.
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

  # Talos reads guestinfo.metadata as base64.
  extra_config = contains(keys(local.cluster_nodes), each.key) ? { "guestinfo.metadata" = base64encode(local.node_metadata[each.key]) } : {}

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
# A VM's address is its declared ipv4 when the guest reports it or reports none,
# else the first IPv4 that the guest reports, without var.vip.

locals {
  guest_ipv4s = {
    for k, v in vsphere_virtual_machine.instances : k => [
      for ip in v.guest_ip_addresses : ip
      if !can(regex(":", ip)) && ip != "127.0.0.1" && ip != var.vip
    ]
  }

  instance_ips = {
    for k, ips in local.guest_ipv4s : k => (
      length(ips) == 0 || contains(ips, coalesce(local.instances_by_name[k].ipv4, "none"))
      ? local.instances_by_name[k].ipv4
      : ips[0]
    )
  }

  instance_ipv6s = {
    for k, v in vsphere_virtual_machine.instances : k => (
      try([for ip in v.guest_ip_addresses : ip if can(regex(":", ip)) && !startswith(ip, "fe80:")][0], null)
    )
  }

  instances_output = [
    for k, v in vsphere_virtual_machine.instances : {
      name        = v.name
      hostname    = k
      ipv4        = local.instance_ips[k]
      ipv6        = local.instance_ipv6s[k]
      status      = v.power_state
      type        = "virtual-machine"
      image       = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
      role        = local.instances_by_name[k].role
      instance_id = v.id
    }
  ]

  controlplanes_output = [
    for k, v in vsphere_virtual_machine.instances : {
      hostname      = k
      endpoint      = local.instance_ips[k] != null ? "${local.instance_ips[k]}:50000" : null
      node          = local.instance_ips[k]
      name          = v.name
      ipv4          = local.instance_ips[k]
      ipv6          = local.instance_ipv6s[k]
      status        = v.power_state
      type          = "virtual-machine"
      image         = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
      instance_id   = v.id
      network_patch = local.node_network_patches[k]
    }
    if local.instances_by_name[k].role == "controlplane" && local.instance_ips[k] != null
  ]

  workers_output = [
    for k, v in vsphere_virtual_machine.instances : {
      hostname      = k
      endpoint      = local.instance_ips[k] != null ? "${local.instance_ips[k]}:50000" : null
      node          = local.instance_ips[k]
      name          = v.name
      ipv4          = local.instance_ips[k]
      ipv6          = local.instance_ipv6s[k]
      status        = v.power_state
      type          = "virtual-machine"
      image         = local.instances_by_name[k].image != null ? local.instances_by_name[k].image : ""
      instance_id   = v.id
      network_patch = local.node_network_patches[k]
    }
    if local.instances_by_name[k].role == "worker" && local.instance_ips[k] != null
  ]
}
