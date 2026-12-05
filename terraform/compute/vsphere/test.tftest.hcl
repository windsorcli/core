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

mock_provider "talos" {
  mock_resource "talos_machine_secrets" {}
  mock_data "talos_machine_configuration" {
    defaults = {
      machine_configuration = "version: v1alpha1\nmachine:\n  type: controlplane\n"
    }
  }
}

# Top-level variables shared across all runs.
variables {
  context_id    = "test"
  datacenter    = "dc-prod"
  cluster       = "cluster-01"
  datastore     = "datastore-01"
  network       = "VM Network"
  talos_version = "1.12.6"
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
# conversion, vmxnet3 NIC type, guestinfo extra_config delivery, and OVF
# deploy block engagement.
run "controlplane_from_ova" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.10:6443"
    per_node_config_patches = {
      "controlplane" = "machine:\n  network:\n    interfaces: []\n"
    }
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
    condition     = contains(keys(vsphere_virtual_machine.instances["controlplane"].extra_config), "guestinfo.talos.config")
    error_message = "Controlplane VM extra_config should include guestinfo.talos.config"
  }

  assert {
    condition     = contains(keys(vsphere_virtual_machine.instances["controlplane"].extra_config), "guestinfo.talos.config.base64")
    error_message = "Controlplane VM extra_config should include guestinfo.talos.config.base64"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_ip_timeout == -1
    error_message = "Static ipv4 should skip the guest-IP waiter"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].wait_for_guest_net_timeout == -1
    error_message = "Static ipv4 should skip the guest-net waiter"
  }
}

# An endpoint IP no control plane uses bakes into the control planes as the shared VIP
run "controlplane_vip_baked" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.5:6443"
    controlplane_vip = true
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 2, image = "talos", ipv4 = "10.5.0.10" },
    ]
  }

  assert {
    condition     = local.vip == "10.5.0.5"
    error_message = "VIP should be the cluster_endpoint host"
  }

  assert {
    condition     = alltrue([for k, v in data.talos_machine_configuration.controlplane : contains(v.config_patches, local.vip_patch)])
    error_message = "Every control-plane machineconfig should carry the VIP patch"
  }
}

# controlplane_vip with an endpoint that is a control-plane IP fails the plan
run "controlplane_vip_rejects_node_ip" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.11:6443"
    controlplane_vip = true
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 2, image = "talos", ipv4 = "10.5.0.10" },
    ]
  }

  expect_failures = [data.talos_machine_configuration.controlplane]
}

# Worker role: guestinfo is delivered to the VM.
run "worker_role" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.10:6443"
    per_node_config_patches = {
      "worker" = "machine:\n  network:\n    interfaces: []\n"
    }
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
    condition     = length(keys(vsphere_virtual_machine.instances["worker"].extra_config)) == 2
    error_message = "Worker VM should receive guestinfo extra_config"
  }
}

# count > 1 expansion: 3 workers produce VMs named worker-1/worker-2/worker-3.
run "count_expansion" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.10:6443"
    per_node_config_patches = {
      "worker-1" = "machine:\n  network:\n    interfaces: []\n"
      "worker-2" = "machine:\n  network:\n    interfaces: []\n"
      "worker-3" = "machine:\n  network:\n    interfaces: []\n"
    }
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
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.10:6443"
    per_node_config_patches = {
      "worker-1" = "machine:\n  network:\n    interfaces: []\n"
      "worker-2" = "machine:\n  network:\n    interfaces: []\n"
    }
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
    talos_version    = "1.12.6"
    cluster_endpoint = "https://talos.plant.local:6443"
    per_node_config_patches = {
      "controlplane" = "machine:\n  network:\n    interfaces:\n    - dhcp: true\n"
    }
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

# Empty cluster_endpoint: no GuestInfo bake; cluster/talos applies after lease.
run "dhcp_empty_endpoint_skips_guestinfo" {
  command = plan

  variables {
    cluster_endpoint = ""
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
    condition     = length(talos_machine_secrets.this) == 0
    error_message = "Empty cluster_endpoint should skip talos_machine_secrets"
  }

  assert {
    condition     = length(keys(vsphere_virtual_machine.instances["controlplane"].extra_config)) == 0
    error_message = "Empty cluster_endpoint should skip GuestInfo extra_config"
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
    error_message = "Net waiter must not require a routable/default-gateway match"
  }
}

# Mixed static + DHCP: the waiter is per-VM, so a DHCP worker does not re-arm
# the guest-net waiter on a static control plane.
run "mixed_static_and_dhcp_waits_per_vm" {
  command = plan

  variables {
    cluster_endpoint = "https://10.5.0.10:6443"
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

# Verifies that common_config_patches may hold several YAML documents
run "common_config_patches_accepts_several_documents" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.5:6443"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, image = "talos", ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, image = "talos", ipv4 = "10.5.0.20" },
    ]
    common_config_patches = "machine: {}\n---\napiVersion: v1alpha1\nkind: RegistryAuthConfig\nname: registry.example.com\nusername: robot\npassword: secret\n"
  }
}

# Role config patches bake last into each role's machineconfig, so they win over the common and network patches
run "role_config_patches_bake_last" {
  command = plan

  variables {
    talos_version               = "1.12.6"
    cluster_endpoint            = "https://10.5.0.10:6443"
    common_config_patches       = "machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"
    controlplane_config_patches = "machine:\n  sysctls:\n    vm.swappiness: \"1\"\n"
    worker_config_patches       = "machine:\n  sysctls:\n    vm.swappiness: \"10\"\n"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, image = "talos", ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, image = "talos", ipv4 = "10.5.0.20" },
    ]
  }

  assert {
    condition     = data.talos_machine_configuration.controlplane["controlplane"].config_patches[0] == var.common_config_patches && data.talos_machine_configuration.controlplane["controlplane"].config_patches[length(data.talos_machine_configuration.controlplane["controlplane"].config_patches) - 1] == var.controlplane_config_patches
    error_message = "The control-plane role patches should bake last"
  }
  assert {
    condition     = data.talos_machine_configuration.worker["worker"].config_patches[0] == var.common_config_patches && data.talos_machine_configuration.worker["worker"].config_patches[length(data.talos_machine_configuration.worker["worker"].config_patches) - 1] == var.worker_config_patches
    error_message = "The worker role patches should bake last"
  }
}

# A malformed role patch fails the plan at compute, where it bakes
run "role_config_patches_reject_malformed_document" {
  command = plan

  variables {
    talos_version               = "1.12.6"
    cluster_endpoint            = "https://10.5.0.10:6443"
    controlplane_config_patches = "machine: {}\n---\nmachine: [unclosed"
    worker_config_patches       = "machine: [unclosed"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, image = "talos", ipv4 = "10.5.0.10" },
    ]
  }

  expect_failures = [
    var.controlplane_config_patches,
    var.worker_config_patches,
  ]
}

# Verifies that volumes and disks bake as kubelet extraMounts and UserVolumeConfig documents per role
run "volumes_and_disks_baked" {
  command = plan

  variables {
    talos_version    = "1.12.6"
    cluster_endpoint = "https://10.5.0.5:6443"
    images = {
      talos = {
        url = "https://factory.talos.dev/image/903b2da78f99adef03cbbd4df6714563823f63218508800751560d3bc3557e40/v1.10.3/vmware-amd64.ova"
      }
    }
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, image = "talos", ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, image = "talos", ipv4 = "10.5.0.20" },
    ]
    controlplane_volumes = ["/var/mnt/cp"]
    worker_volumes       = ["/data:/var/local"]
    controlplane_disks   = [{ name = "cp-data", size = 20 }]
    worker_disks         = [{ name = "raw", device = "/dev/sdb" }, { selector = "disk.serial == 'abc'" }]
  }

  assert {
    condition     = contains(data.talos_machine_configuration.controlplane["controlplane"].config_patches, yamlencode({ machine = { kubelet = { extraMounts = [{ source = "/var/mnt/cp", destination = "/var/mnt/cp", type = "bind", options = ["rbind", "rw"] }] } } }))
    error_message = "Control-plane volumes should bake as kubelet extraMounts"
  }

  assert {
    condition     = contains(data.talos_machine_configuration.worker["worker"].config_patches, yamlencode({ machine = { kubelet = { extraMounts = [{ source = "/var/local", destination = "/var/local", type = "bind", options = ["rbind", "rw"] }] } } }))
    error_message = "Worker volumes should bake as kubelet extraMounts on the destination path"
  }

  assert {
    condition     = length([for p in data.talos_machine_configuration.controlplane["controlplane"].config_patches : p if try(yamldecode(p).kind, "") == "UserVolumeConfig" && try(yamldecode(p).provisioning.diskSelector.match, "") == "!system_disk && disk.size == 20u * GB"]) == 1
    error_message = "Control-plane size-only disk should bake as a size-matched UserVolumeConfig"
  }

  assert {
    condition     = [for p in data.talos_machine_configuration.worker["worker"].config_patches : yamldecode(p).name if try(yamldecode(p).kind, "") == "UserVolumeConfig"] == ["raw", "disk-1"]
    error_message = "Worker disks should bake one UserVolumeConfig each"
  }

  assert {
    condition     = length([for p in data.talos_machine_configuration.worker["worker"].config_patches : p if try(yamldecode(p).volumeType, "") == "disk"]) == 1
    error_message = "Worker device disk should bake as a raw block volume"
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

# A baked control plane applied at Talos 1.12.6, the starting state for the runs below.
run "baked_controlplane_applied" {
  command = apply

  variables {
    cluster_endpoint = "https://10.5.0.10:6443"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
    ]
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].extra_config["guestinfo.talos.config"] == base64encode("version: v1alpha1\nmachine:\n  type: controlplane\n")
    error_message = "Applied VM should carry the rendered machineconfig in guestinfo"
  }
}

# A changed machineconfig leaves the applied guestinfo in place.
run "machineconfig_change_keeps_extra_config" {
  command = plan

  variables {
    cluster_endpoint   = "https://10.5.0.10:6443"
    kubernetes_version = "1.35.1"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
    ]
  }

  override_data {
    target = data.talos_machine_configuration.controlplane
    values = {
      machine_configuration = "version: v1alpha1\nmachine:\n  type: controlplane\n  kubelet: {}\n"
    }
  }

  assert {
    condition     = local.guestinfo_configs["controlplane"] == base64encode("version: v1alpha1\nmachine:\n  type: controlplane\n  kubelet: {}\n")
    error_message = "The rendered machineconfig should reflect the override"
  }

  assert {
    condition     = vsphere_virtual_machine.instances["controlplane"].extra_config["guestinfo.talos.config"] == base64encode("version: v1alpha1\nmachine:\n  type: controlplane\n")
    error_message = "extra_config should keep the create-time machineconfig"
  }
}

# A Talos upgrade whose patch number gains a digit passes the downgrade guard.
run "talos_upgrade_accepted" {
  command = plan

  variables {
    talos_version    = "1.12.10"
    cluster_endpoint = "https://10.5.0.10:6443"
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
    talos_version    = "1.11.5"
    cluster_endpoint = "https://10.5.0.10:6443"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
    ]
  }

  expect_failures = [talos_machine_secrets.this]
}

# machine_configurations carries each baked node's rendered machineconfig.
run "machine_configurations_per_baked_node" {
  command = apply

  variables {
    cluster_endpoint = "https://10.5.0.10:6443"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, ipv4 = "10.5.0.20" },
    ]
  }

  override_data {
    target = data.talos_machine_configuration.worker
    values = {
      machine_configuration = "version: v1alpha1\nmachine:\n  type: worker\n"
    }
  }

  assert {
    condition     = nonsensitive(output.machine_configurations["controlplane"]) == "version: v1alpha1\nmachine:\n  type: controlplane\n"
    error_message = "machine_configurations should hold the control plane's rendered config"
  }

  assert {
    condition     = nonsensitive(output.machine_configurations["worker"]) == "version: v1alpha1\nmachine:\n  type: worker\n"
    error_message = "machine_configurations should hold the worker's rendered config"
  }
}

# machine_configurations is empty without a baked machineconfig.
run "machine_configurations_empty_without_endpoint" {
  command = plan

  variables {
    cluster_endpoint = ""
    instances = [
      { name = "controlplane", role = "controlplane", count = 1 },
    ]
  }

  assert {
    condition     = length(nonsensitive(output.machine_configurations)) == 0
    error_message = "machine_configurations should be empty when cluster_endpoint is empty"
  }
}
