mock_provider "vsphere" {
  mock_data "vsphere_datacenter" {
    defaults = {
      id = "datacenter-01"
    }
  }
  mock_data "vsphere_datastore" {
    defaults = {
      id = "datastore-01"
    }
  }
  mock_data "vsphere_compute_cluster" {
    defaults = {
      id               = "cluster-01"
      resource_pool_id = "pool-root"
    }
  }
  mock_data "vsphere_resource_pool" {
    defaults = {
      id = "pool-named"
    }
  }
  mock_data "vsphere_network" {
    defaults = {
      id = "network-01"
    }
  }
  mock_resource "vsphere_virtual_machine" {
    defaults = {
      guest_ip_addresses = []
      power_state        = "poweredOn"
    }
  }
}

mock_provider "talos" {}

# Top-level variables shared across all runs.
variables {
  context_id      = "test"
  datacenter      = "dc-prod"
  cluster         = "cluster-01"
  datastore       = "datastore-01"
  network         = "VM Network"
  talos_version   = "1.12.6"
  network_gateway = "10.5.0.1"
}

# No instances: confirms the module produces no VMs.
run "empty_module" {
  command = plan

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 0
    error_message = "No VMs expected when instances list is empty"
  }
}

# Single controlplane from OVA: verifies CPU propagation, GiB→MiB memory
# conversion, vmxnet3 NIC type, guestinfo metadata, and OVF
# deploy block engagement.
run "controlplane_from_ova" {
  command = plan

  variables {
    talos_version = "1.12.6"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        image          = "talos"
        cpu            = 4
        memory         = 8
        root_disk_size = 30
        ipv4           = "10.5.0.10"
        notes          = "Talos control plane node"
      }
    ]
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 1
    error_message = "Single controlplane instance should produce one VM"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].name == "controlplane"
    error_message = "VM name should match instance name when count=1"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].num_cpus == 4
    error_message = "num_cpus should propagate from instance.cpu"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].memory == 8 * 1024
    error_message = "memory should be converted from GiB to MiB (8 * 1024 = 8192)"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].annotation == "Talos control plane node\nwindsorcli.dev/context-id: test\nwindsorcli.dev/managed-by: windsor"
    error_message = "annotation should carry the instance notes and windsor lines"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].network_interface[0].adapter_type == "vmxnet3"
    error_message = "NIC adapter should be vmxnet3 for vSphere performance compatibility"
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances["controlplane"].ovf_deploy) == 1
    error_message = "OVF deploy block should fire when instance references a valid image URL"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].extra_config == tomap({ "guestinfo.metadata" = base64encode(local.node_metadata["controlplane"]) })
    error_message = "extra_config should hold only the base64 guestinfo metadata"
  }

  assert {
    condition = yamldecode(local.node_metadata["controlplane"]) == {
      "instance-id"    = "controlplane"
      "local-hostname" = "controlplane"
      network = {
        version = 2
        ethernets = {
          eth0 = {
            addresses   = ["10.5.0.10/16"]
            gateway4    = "10.5.0.1"
            nameservers = { addresses = ["1.1.1.1", "8.8.8.8"] }
          }
        }
      }
    }
    error_message = "The metadata should hold the hostname and the static address"
  }
}

# Worker role: guestinfo is delivered to the VM.
run "worker_role" {
  command = plan

  variables {
    talos_version = "1.12.6"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      {
        name           = "worker"
        role           = "worker"
        count          = 1
        image          = "talos"
        cpu            = 4
        memory         = 8
        root_disk_size = 50
        ipv4           = "10.5.0.20"
      }
    ]
  }

  assert {
    condition     = keys(vsphere_virtual_machine.instances["worker"].extra_config) == tolist(["guestinfo.metadata"])
    error_message = "Worker VM should receive the guestinfo metadata"
  }
}

# count > 1 expansion: 3 workers produce VMs named worker-1/worker-2/worker-3.
run "count_expansion" {
  command = plan

  variables {
    talos_version = "1.12.6"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      {
        name   = "worker"
        role   = "worker"
        count  = 3
        image  = "talos"
        cpu    = 4
        memory = 8
        ipv4   = "10.5.0.20"
      }
    ]
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 3
    error_message = "count=3 should produce 3 VMs"
  }

  assert {
    condition     = contains(keys(vsphere_virtual_machine.instances), "worker-1") && contains(keys(vsphere_virtual_machine.instances), "worker-2") && contains(keys(vsphere_virtual_machine.instances), "worker-3")
    error_message = "Pool VMs should be named worker-1, worker-2, worker-3"
  }
}

# A single control plane gets no anti-affinity rule.
run "controlplane_anti_affinity_single" {
  command = plan

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 2, ipv4 = "10.5.0.20" },
    ]
  }

  assert {
    condition     = length(vsphere_compute_cluster_vm_anti_affinity_rule.controlplane) == 0
    error_message = "One control plane should produce no anti-affinity rule"
  }
}

# Three control planes get one soft rule that lists only the control-plane VMs.
run "controlplane_anti_affinity_ha" {
  command = apply

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 3, ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 2, ipv4 = "10.5.0.20" },
    ]
  }

  assert {
    condition     = length(vsphere_compute_cluster_vm_anti_affinity_rule.controlplane) == 1
    error_message = "Three control planes should produce one anti-affinity rule"
  }

  assert {
    condition     = vsphere_compute_cluster_vm_anti_affinity_rule.controlplane[0].name == "windsor-test-controlplane"
    error_message = "Rule name should be windsor-<context>-controlplane"
  }

  assert {
    condition     = vsphere_compute_cluster_vm_anti_affinity_rule.controlplane[0].compute_cluster_id == "cluster-01"
    error_message = "Rule should target the looked-up compute cluster"
  }

  assert {
    condition     = !vsphere_compute_cluster_vm_anti_affinity_rule.controlplane[0].mandatory
    error_message = "Rule should be soft so co-located VMs can power on"
  }

  assert {
    condition = toset(vsphere_compute_cluster_vm_anti_affinity_rule.controlplane[0].virtual_machine_ids) == toset([
      for k in ["controlplane-1", "controlplane-2", "controlplane-3"] : vsphere_virtual_machine.instances[k].id
    ])
    error_message = "Rule should list exactly the three control-plane VM IDs"
  }

  assert {
    condition = terraform_data.controlplane_ids[0].output == [
      for k in ["controlplane-1", "controlplane-2", "controlplane-3"] : vsphere_virtual_machine.instances[k].id
    ]
    error_message = "Replacement trigger should hold only the control-plane VM IDs"
  }
}

# No cluster VMs: when there are no controlplane or worker instances,
# talos_machine_secrets should not be created.
run "no_cluster_vms_no_secrets" {
  command = plan
  assert {
    condition     = length(talos_machine_secrets.this) == 0
    error_message = "No talos_machine_secrets should be created when there are no cluster instances"
  }
}

# Non-cluster VM (custom role): no guestinfo set, no OVF deploy when no image.
run "non_cluster_vm" {
  command = plan

  variables {
    instances = [
      {
        name   = "historian"
        role   = "historian"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 1
    error_message = "Non-cluster VM should still be created"
  }

  assert {
    condition     = length(keys(vsphere_virtual_machine.instances["historian"].extra_config)) == 0
    error_message = "Non-cluster VM should have empty extra_config"
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances["historian"].ovf_deploy) == 0
    error_message = "No OVF deploy when instance has no image"
  }
}

# Blank disk: instance with empty image creates a VM without OVF deploy.
run "blank_disk_no_image" {
  command = plan

  variables {
    instances = [
      {
        name           = "jumpbox"
        count          = 1
        cpu            = 2
        memory         = 4
        root_disk_size = 50
      }
    ]
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 1
    error_message = "VM should be created even without an image"
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances["jumpbox"].ovf_deploy) == 0
    error_message = "No OVF deploy when instance.image is empty"
  }
}

# Named resource pool: when resource_pool is non-empty, the module resolves the
# named pool data source and the VM's resource_pool_id is wired to it.
run "named_resource_pool" {
  command = plan

  variables {
    resource_pool = "talos-pool"
    instances = [
      {
        name   = "cp"
        role   = "controlplane"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = length(data.vsphere_resource_pool.named) == 1
    error_message = "Named resource pool data source should be created when resource_pool is set"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["cp"].resource_pool_id == data.vsphere_resource_pool.named[0].id
    error_message = "VM resource_pool_id should reference the named pool, not the cluster root"
  }
}

# Root resource pool: empty resource_pool suppresses the named pool data source.
run "root_resource_pool" {
  command = plan

  assert {
    condition     = length(data.vsphere_resource_pool.named) == 0
    error_message = "Named pool data source should be suppressed when resource_pool is empty"
  }
}

# Explicit folder: operator-supplied folder path is passed through verbatim.
run "custom_folder" {
  command = plan

  variables {
    folder = "prod/talos"
    instances = [
      {
        name   = "cp"
        role   = "controlplane"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["cp"].folder == "prod/talos"
    error_message = "Explicit folder should be used verbatim"
  }
}

# Default folder: empty folder falls back to "windsor-{context_id}".
run "default_folder" {
  command = plan

  variables {
    instances = [
      {
        name   = "cp"
        role   = "controlplane"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["cp"].folder == "windsor-test"
    error_message = "Empty folder should default to windsor-{context_id}"
  }
}

# Image URL missing an http(s):// scheme triggers the images variable validation.
run "validation_image_url_missing_scheme" {
  command = plan

  variables {
    images = {
      bad = {
        url = "factory.talos.dev/image/abc/v1.10.3/vmware-amd64.ova"
      }
    }
  }

  expect_failures = [
    var.images,
  ]
}

# Last-octet overflow: a pool starting at .254 with count=3 would need octets
# .254-.256, which is invalid. The instances validation should reject it.
run "validation_ipv4_octet_overflow" {
  command = plan

  variables {
    instances = [
      {
        name  = "worker"
        role  = "worker"
        count = 3
        ipv4  = "10.5.0.254"
      }
    ]
  }

  expect_failures = [
    var.instances,
  ]
}

# Boundary case: a pool ending exactly at .255 is valid.
run "validation_ipv4_octet_at_boundary" {
  command = plan

  variables {
    talos_version = "1.12.6"
    instances = [
      {
        name  = "worker"
        role  = "worker"
        count = 2
        ipv4  = "10.5.0.254"
      }
    ]
  }

  assert {
    condition     = length(vsphere_virtual_machine.instances) == 2
    error_message = "count=2 starting at .254 should produce 2 VMs (.254, .255)"
  }
}

# Omit ipv4: cluster VMs wait on guest.net for a DHCP lease (no gateway required).
run "dhcp_waits_for_guest_net" {
  command = plan

  variables {
    talos_version = "1.12.6"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        image          = "talos"
        cpu            = 4
        memory         = 8
        root_disk_size = 30
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_ip_timeout == -1
    error_message = "DHCP must not use the legacy guest.ipAddress waiter"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_net_timeout == 10
    error_message = "DHCP (no ipv4) should wait 10 minutes for guest net"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_net_routable == false
    error_message = "Net waiter must not require a routable/default-gateway match (minimal vmtoolsd reports none)"
  }
}

# A DHCP node requests a lease in its metadata, and cluster/talos can own the machine secrets.
run "dhcp_without_generated_secrets" {
  command = plan

  variables {
    generate_machine_secrets = false
    network_gateway          = null
    network_nameservers      = []
    instances                = [{ name = "controlplane", role = "controlplane" }]
  }

  assert {
    condition     = length(talos_machine_secrets.this) == 0 && nonsensitive(output.machine_secrets == null && output.client_configuration == null)
    error_message = "generate_machine_secrets = false should create no secrets and output null"
  }

  assert {
    condition     = yamldecode(local.node_metadata["controlplane"]).network.ethernets.eth0 == { dhcp4 = true, nameservers = { addresses = [] } }
    error_message = "The metadata of a node without ipv4 should request DHCP"
  }

  assert {
    condition     = yamldecode(local.node_network_patches["controlplane"]) == { machine = { network = { interfaces = [{ deviceSelector = { physical = true }, dhcp = true }] } } }
    error_message = "The patch of a node without ipv4 should request DHCP and set no resolvers"
  }
}

# A static cluster node needs a gateway.
run "validation_static_node_without_gateway" {
  command = plan

  variables {
    network_gateway = null
    instances       = [{ name = "controlplane", role = "controlplane", ipv4 = "10.5.0.10" }]
  }

  expect_failures = [var.network_gateway]
}

# Mixed static + DHCP: the waiter is per-VM, so a DHCP worker does not re-arm
# the guest-net waiter on a static control plane.
run "mixed_static_and_dhcp_waits_per_vm" {
  command = plan

  variables {
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        image          = "talos"
        cpu            = 4
        memory         = 8
        root_disk_size = 30
        ipv4           = "10.5.0.10"
      },
      {
        name           = "worker"
        role           = "worker"
        count          = 1
        image          = "talos"
        cpu            = 4
        memory         = 8
        root_disk_size = 30
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_ip_timeout == -1
    error_message = "Static control plane should keep the guest-IP waiter disabled even when a DHCP worker is present"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_net_timeout == -1
    error_message = "Static control plane should keep the guest-net waiter disabled even when a DHCP worker is present"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["worker"].wait_for_guest_ip_timeout == -1
    error_message = "DHCP worker must not use the legacy guest.ipAddress waiter"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["worker"].wait_for_guest_net_timeout == 10
    error_message = "DHCP worker (no ipv4) should wait 10 minutes for guest net"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["worker"].wait_for_guest_net_routable == false
    error_message = "Net waiter must not require a routable/default-gateway match"
  }
}

# name_suffix: the VM name carries the suffix, the instance key does not.
run "name_suffix" {
  command = plan

  variables {
    name_suffix = "-ctx1"
    instances = [
      {
        name   = "cp"
        role   = "controlplane"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["cp"].name == "cp-ctx1"
    error_message = "VM name should carry name_suffix"
  }

  assert {
    condition     = output.instances[0].hostname == "cp"
    error_message = "Output hostname should stay unsuffixed"
  }
}

# Annotation: VM notes carry the context id and managed-by lines after any instance notes.
run "annotation_context_id" {
  command = plan

  variables {
    instances = [
      {
        name   = "cp"
        role   = "controlplane"
        count  = 1
        cpu    = 2
        memory = 4
        notes  = "Talos control plane node"
      },
      {
        name   = "vm"
        count  = 1
        cpu    = 2
        memory = 4
      }
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["cp"].annotation == "Talos control plane node\nwindsorcli.dev/context-id: test\nwindsorcli.dev/managed-by: windsor"
    error_message = "Annotation should append context id and managed-by to instance notes"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["vm"].annotation == "windsorcli.dev/context-id: test\nwindsorcli.dev/managed-by: windsor"
    error_message = "Annotation without notes should hold only the windsor lines"
  }
}

# A control plane applied at Talos 1.12.6, the starting state for the runs below.
run "controlplane_applied" {
  command = apply

  variables {
    instances = [{ name = "controlplane", role = "controlplane", ipv4 = "10.5.0.10" }]
  }
}

# Changed metadata leaves the guestinfo of an existing VM in place.
run "metadata_change_keeps_extra_config" {
  command = plan

  variables {
    network_nameservers = ["10.5.0.2"]
    instances           = [{ name = "controlplane", role = "controlplane", ipv4 = "10.5.0.10" }]
  }

  assert {
    condition     = strcontains(local.node_metadata["controlplane"], "10.5.0.2") && !strcontains(base64decode(vsphere_virtual_machine.instances["controlplane"].extra_config["guestinfo.metadata"]), "10.5.0.2")
    error_message = "extra_config should keep the create-time metadata"
  }
}

# A Talos upgrade whose patch number gains a digit passes the downgrade guard.
run "talos_upgrade_accepted" {
  command = plan

  variables {
    talos_version = "1.12.10"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
    ]
  }

  assert {
    condition     = talos_machine_secrets.this[0].talos_version == "v1.12.6"
    error_message = "Secrets should keep the Talos version they were created with"
  }
}

# A Talos downgrade fails at plan.
run "talos_downgrade_rejected" {
  command = plan

  variables {
    talos_version = "1.11.5"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
    ]
  }

  expect_failures = [talos_machine_secrets.this]
}

# Each cluster node carries the address patch that cluster/talos applies.
run "network_patch_per_node" {
  command = apply

  variables {
    network_cidr        = "10.5.0.0/20"
    network_nameservers = ["10.5.0.2"]
    instances = [
      { name = "controlplane", role = "controlplane", ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 2, ipv4 = "10.5.0.20" },
      { name = "historian", role = "historian", ipv4 = "10.5.0.30" },
    ]
  }

  assert {
    condition = yamldecode(output.controlplanes[0].network_patch) == {
      machine = {
        network = {
          interfaces = [{
            deviceSelector = { physical = true }
            dhcp           = false
            addresses      = ["10.5.0.10/20"]
            routes         = [{ network = "0.0.0.0/0", gateway = "10.5.0.1" }]
          }]
          nameservers = ["10.5.0.2"]
        }
      }
    }
    error_message = "The control plane patch should set its static address"
  }

  assert {
    condition     = [for w in output.workers : yamldecode(w.network_patch).machine.network.interfaces[0].addresses[0]] == ["10.5.0.20/20", "10.5.0.21/20"]
    error_message = "Each worker patch should set its own static address"
  }

  assert {
    condition     = output.controlplanes[0].instance_id == vsphere_virtual_machine.instances["controlplane"].id && output.workers[1].instance_id == vsphere_virtual_machine.instances["worker-2"].id
    error_message = "Each node should carry the ID of its VM"
  }

  assert {
    condition     = !contains(keys(local.node_metadata), "historian")
    error_message = "A VM outside the cluster should have no metadata"
  }
}

# Verifies that a node address is never the VIP, and that a declared address wins when the guest reports it
run "node_address_without_vip" {
  command = plan

  override_resource {
    target          = vsphere_virtual_machine.instances["static"]
    override_during = plan
    values          = { guest_ip_addresses = ["10.5.0.100", "10.5.0.11"] }
  }
  override_resource {
    target          = vsphere_virtual_machine.instances["pods"]
    override_during = plan
    values          = { guest_ip_addresses = ["10.244.0.1", "10.5.0.12"] }
  }
  override_resource {
    target          = vsphere_virtual_machine.instances["leased"]
    override_during = plan
    values          = { guest_ip_addresses = ["10.5.0.100", "10.5.0.57"] }
  }
  override_resource {
    target          = vsphere_virtual_machine.instances["moved"]
    override_during = plan
    values          = { guest_ip_addresses = ["10.5.0.14"] }
  }

  variables {
    vip = "10.5.0.100"
    instances = [
      { name = "static", role = "controlplane", ipv4 = "10.5.0.11" },
      { name = "pods", role = "controlplane", ipv4 = "10.5.0.12" },
      { name = "leased", role = "controlplane" },
      { name = "moved", role = "controlplane", ipv4 = "10.5.0.24" },
    ]
  }

  assert {
    condition     = { for n in output.controlplanes : n.hostname => n.node } == { static = "10.5.0.11", pods = "10.5.0.12", leased = "10.5.0.57", moved = "10.5.0.14" }
    error_message = "A node should have its declared address when the guest reports it, else the first guest address without the VIP"
  }
}
