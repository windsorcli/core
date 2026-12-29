# The Nutanix Compute module creates Talos VMs on a Nutanix AHV cluster through the Prism Central v3 API.
# Each VM boots the stock Talos metal ISO into maintenance mode, and cluster/talos applies the machine config.
# Provider connection details are read from the NUTANIX_* environment variables.

# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    nutanix = {
      source  = "nutanix/nutanix"
      version = "2.5.1"
    }
    time = {
      source  = "hashicorp/time"
      version = "0.14.2"
    }
  }
}

# =============================================================================
# Cluster and Subnet Lookup
# =============================================================================

locals {
  # artifact: type=file url=https://github.com/siderolabs/talos/releases/download/v1.14.7/metal-amd64.iso sha256=8f426aa9fca789a434b24bb64714cb53e8aa5b08d70e9c645554cac24972db4f
  iso_url           = coalesce(var.image_url, "https://github.com/siderolabs/talos/releases/download/v${var.talos_version}/metal-amd64.iso")
  instances_by_name = { for inst in var.instances : inst.name => inst }
}

# The nutanix_cluster is the Prism Element cluster that hosts the VMs.
data "nutanix_cluster" "this" {
  name = var.cluster_name
}

# The nutanix_subnet is the subnet the VM NICs attach to.
data "nutanix_subnet" "this" {
  subnet_name = var.subnet_name
}

# =============================================================================
# Talos ISO
# =============================================================================

# The nutanix_image is the stock Talos metal ISO, which the cluster downloads from local.iso_url.
resource "nutanix_image" "talos" {
  name        = "talos-v${var.talos_version}-metal-amd64${var.name_suffix}"
  description = "Talos v${var.talos_version} metal ISO"
  image_type  = "ISO_IMAGE"
  source_uri  = local.iso_url
}

# =============================================================================
# Virtual Machines
# =============================================================================

# The nutanix_virtual_machine is one Talos node with UEFI boot, the ISO on a SATA CD-ROM, and an empty SCSI install disk.
# The install disk is first in the boot order, so a node boots from the ISO only while the disk is empty.
resource "nutanix_virtual_machine" "instances" {
  for_each = local.instances_by_name

  name                   = "${each.key}${var.name_suffix}"
  description            = each.value.notes
  cluster_uuid           = data.nutanix_cluster.this.id
  num_vcpus_per_socket   = each.value.cpu
  num_sockets            = 1
  memory_size_mib        = each.value.memory * 1024
  boot_type              = "UEFI"
  boot_device_order_list = ["DISK", "CDROM"]
  boot_device_disk_address = {
    adapter_type = "SCSI"
    device_index = 0
  }

  disk_list {
    data_source_reference = {
      kind = "image"
      uuid = nutanix_image.talos.id
    }
    device_properties {
      device_type = "CDROM"
      disk_address = {
        adapter_type = "SATA"
        device_index = 0
      }
    }
  }

  disk_list {
    disk_size_mib = each.value.root_disk_size * 1024
    device_properties {
      device_type = "DISK"
      disk_address = {
        adapter_type = "SCSI"
        device_index = 0
      }
    }
  }

  nic_list {
    subnet_uuid = data.nutanix_subnet.this.id
    model       = var.nic_model
    mac_address = each.value.mac_address
  }

  lifecycle {
    precondition {
      condition     = try(data.nutanix_cluster.this.id, "") != ""
      error_message = "Nutanix cluster '${var.cluster_name}' was not found in Prism Central. Set nutanix.cluster to the name of a Prism Element cluster."
    }

    precondition {
      condition     = try(data.nutanix_subnet.this.id, "") != ""
      error_message = "Nutanix subnet '${var.subnet_name}' was not found in Prism Central. Set nutanix.subnet to the name of an existing subnet."
    }
  }
}

# =============================================================================
# Guest Addresses
# =============================================================================

# The time_sleep gives each guest time to boot Talos and obtain a DHCP address before the VM is read.
resource "time_sleep" "guest_ipv4" {
  count = length(var.instances) > 0 ? 1 : 0

  create_duration = var.ip_wait_duration

  depends_on = [nutanix_virtual_machine.instances]
}

# The nutanix_virtual_machine data source reads the address Prism Central reports for each guest.
data "nutanix_virtual_machine" "guest" {
  for_each = nutanix_virtual_machine.instances

  vm_id = each.value.id

  depends_on = [time_sleep.guest_ipv4]
}

# The apply fails when any guest has no IPv4 address after ip_wait_duration.
resource "terraform_data" "guest_addresses" {
  lifecycle {
    postcondition {
      condition     = alltrue([for k, ip in local.instance_ips : ip != null])
      error_message = "Prism Central reported no IPv4 address for: ${join(", ", [for k, ip in local.instance_ips : k if ip == null])}. Increase ip_wait_duration or check the subnet DHCP."
    }
  }

  depends_on = [data.nutanix_virtual_machine.guest]
}

locals {
  instance_ips = {
    for k, v in data.nutanix_virtual_machine.guest : k => try(
      [for ip in flatten([for nic in v.nic_list : [for ep in nic.ip_endpoint_list : ep.ip]]) : ip if ip != null && ip != "" && length(regexall(":", ip)) == 0][0],
      null
    )
  }

  instances = [
    for k, v in nutanix_virtual_machine.instances : {
      name        = v.name
      hostname    = k
      ipv4        = local.instance_ips[k]
      ipv6        = null
      status      = lower(v.power_state)
      type        = "virtual-machine"
      image       = "talos"
      role        = local.instances_by_name[k].role
      instance_id = v.id
    }
  ]

  controlplanes = [
    for k, v in nutanix_virtual_machine.instances : {
      hostname       = k
      endpoint       = "${local.instance_ips[k]}:50000"
      node           = local.instance_ips[k]
      name           = v.name
      ipv4           = local.instance_ips[k]
      status         = lower(v.power_state)
      type           = "virtual-machine"
      image          = "talos"
      instance_id    = v.id
      config_patches = ""
    }
    if local.instances_by_name[k].role == "controlplane" && local.instance_ips[k] != null
  ]

  workers = [
    for k, v in nutanix_virtual_machine.instances : {
      hostname       = k
      endpoint       = "${local.instance_ips[k]}:50000"
      node           = local.instance_ips[k]
      name           = v.name
      ipv4           = local.instance_ips[k]
      status         = lower(v.power_state)
      type           = "virtual-machine"
      image          = "talos"
      instance_id    = v.id
      config_patches = ""
    }
    if local.instances_by_name[k].role == "worker" && local.instance_ips[k] != null
  ]
}
