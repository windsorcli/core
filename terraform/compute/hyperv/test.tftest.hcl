mock_provider "hyperv" {
  mock_resource "hyperv_virtual_switch" {}
  mock_resource "hyperv_image_file" {
    defaults = {
      destination_path = "C:\\hyperv\\images\\mock.vhdx"
    }
  }
  mock_data "hyperv_iso_volume" {
    defaults = {
      sha256         = "0000000000000000000000000000000000000000000000000000000000000000"
      size_bytes     = 1024
      content_base64 = ""
    }
  }
  mock_resource "hyperv_vhd" {}
  mock_resource "hyperv_vm" {}
  mock_data "hyperv_vm_state" {}
}

mock_provider "time" {
  mock_resource "time_sleep" {}
}

mock_provider "talos" {
  mock_resource "talos_machine_secrets" {}
  mock_data "talos_machine_configuration" {
    defaults = {
      machine_configuration = "version: v1alpha1\nmachine:\n  type: controlplane\n  # mocked machineconfig\n"
    }
  }
}

# Verifies the module creates a virtual switch with the default Internal type
# and emits a windsor-{context_id} switch name when network_name is empty.
run "minimal_configuration" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(hyperv_virtual_switch.main) == 1
    error_message = "Virtual switch should be created by default"
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].name == "windsor-test"
    error_message = "Switch name should default to windsor-{context_id}"
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].switch_type == "Internal"
    error_message = "Switch type should default to Internal"
  }

  assert {
    condition     = length(hyperv_image_file.images) == 0
    error_message = "No image_file resources expected when images map is empty"
  }

  assert {
    condition     = length(hyperv_vm.instances) == 0
    error_message = "No VMs expected when instances list is empty"
  }
}

# Tests create_network=false: no switch resource is created, but instances still
# bind their NICs to network_name as a pre-existing switch on the host.
run "external_switch_byo_network" {
  command = plan

  variables {
    context_id     = "test"
    network_name   = "lab-existing"
    create_network = false
  }

  assert {
    condition     = length(hyperv_virtual_switch.main) == 0
    error_message = "create_network=false should suppress switch creation"
  }
}

# External switch with a host NIC binding. Only valid for switch_type=External;
# net_adapter_names should be passed through.
run "external_switch" {
  command = plan

  variables {
    context_id        = "test"
    switch_type       = "External"
    net_adapter_names = ["Ethernet"]
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].switch_type == "External"
    error_message = "switch_type should be External"
  }

  assert {
    condition     = length(hyperv_virtual_switch.main[0].net_adapter_names) == 1 && hyperv_virtual_switch.main[0].net_adapter_names[0] == "Ethernet"
    error_message = "net_adapter_names should bind the External switch to the named host NIC"
  }
}

# The destroy acknowledgement defaults to false and passes through on External switches.
run "external_switch_force_management_os_migration_default" {
  command = plan

  variables {
    context_id        = "test"
    switch_type       = "External"
    net_adapter_names = ["Ethernet"]
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].force_management_os_migration == false
    error_message = "force_management_os_migration should default to false"
  }
}

run "external_switch_force_management_os_migration_set" {
  command = plan

  variables {
    context_id                    = "test"
    switch_type                   = "External"
    net_adapter_names             = ["Ethernet"]
    force_management_os_migration = true
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].force_management_os_migration == true
    error_message = "force_management_os_migration should pass through to the External switch"
  }
}

# Non-External switches leave the acknowledgement unset.
run "internal_switch_ignores_force_management_os_migration" {
  command = plan

  variables {
    context_id                    = "test"
    switch_type                   = "Internal"
    force_management_os_migration = true
  }

  assert {
    condition     = hyperv_virtual_switch.main[0].force_management_os_migration == null
    error_message = "force_management_os_migration should be null on non-External switches"
  }
}

# Image-file URL mode: provider downloads the VHDX and verifies SHA-256.
# Expanded instances reference the image by map key, which becomes the
# differencing-VHD parent path.
run "url_image_with_instance" {
  command = plan

  variables {
    context_id = "test"
    images = {
      talos = {
        destination_path = "C:\\hyperv\\images\\talos.vhdx"
        url              = "https://factory.talos.dev/image/test/v1.12.6/hyperv-amd64.vhdx"
        checksum         = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
      }
    }
    instances = [
      {
        name           = "controlplane"
        count          = 1
        image          = "talos"
        cpu            = 2
        memory         = 4
        root_disk_size = 30
        ipv4           = "10.5.0.10"
      },
    ]
  }

  assert {
    condition     = length(hyperv_image_file.images) == 1
    error_message = "Single image should produce one image_file resource"
  }

  assert {
    condition     = hyperv_image_file.images["talos"].destination_path == "C:\\hyperv\\images\\talos.vhdx"
    error_message = "image_file destination_path should match the input"
  }

  assert {
    condition     = hyperv_image_file.images["talos"].url.runner_download == true
    error_message = "url.runner_download should default true"
  }

  assert {
    condition     = length(hyperv_vm.instances) == 1
    error_message = "Single instance with count=1 should produce one VM"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].name == "controlplane"
    error_message = "VM name should match instance name when count=1"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].generation == 2
    error_message = "VM generation should default to 2"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].cpu.count == 2
    error_message = "VM cpu.count should propagate"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].memory.startup_bytes == 4 * 1024 * 1024 * 1024
    error_message = "VM memory.startup_bytes should be GiB-converted"
  }

  assert {
    condition     = hyperv_vhd.instance_root["controlplane"].vhd_type == "differencing"
    error_message = "Instance root VHD should be differencing when an image is bound"
  }

  assert {
    condition     = hyperv_vhd.instance_root["controlplane"].path == "C:\\hyperv\\vhds\\controlplane.vhdx"
    error_message = "Default root VHD path should be vhd_dir\\<name>.vhdx"
  }
}

# count > 1 expansion: pool stamps -1, -2 suffixes; sequential IPv4 increments.
run "instance_count_expansion" {
  command = plan

  variables {
    context_id = "test"
    instances = [
      {
        name   = "worker"
        count  = 3
        image  = ""
        cpu    = 4
        memory = 4
        ipv4   = "10.5.0.20"
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances) == 3
    error_message = "count=3 should produce 3 VMs"
  }

  assert {
    condition     = contains(keys(hyperv_vm.instances), "worker-1") && contains(keys(hyperv_vm.instances), "worker-2") && contains(keys(hyperv_vm.instances), "worker-3")
    error_message = "Pool VMs should be named worker-1, worker-2, worker-3"
  }

  assert {
    condition     = hyperv_vhd.instance_root["worker-1"].vhd_type == "dynamic"
    error_message = "Empty image should produce a fresh dynamic VHDX (no parent)"
  }

  assert {
    condition     = alltrue([for w in output.workers : w.instance_id != null && w.instance_id != ""])
    error_message = "workers[].instance_id should surface each VM's resource id"
  }
}

# Dynamic memory: when memory_max is set, the module enables Hyper-V dynamic
# memory and binds startup/min/max accordingly.
run "dynamic_memory" {
  command = plan

  variables {
    context_id = "test"
    instances = [
      {
        name       = "elastic"
        count      = 1
        image      = ""
        cpu        = 2
        memory     = 4
        memory_max = 8
      },
    ]
  }

  assert {
    condition     = hyperv_vm.instances["elastic"].memory.dynamic == true
    error_message = "memory_max should opt into dynamic memory"
  }

  assert {
    condition     = hyperv_vm.instances["elastic"].memory.max_bytes == 8 * 1024 * 1024 * 1024
    error_message = "max_bytes should match memory_max in GiB"
  }
}

# url-mode image with compression: provider downloads the compressed artifact,
# verifies the SHA against the publisher's compressed-bytes checksum, then
# decompresses on the runner before streaming to the host.
run "url_image_with_compression" {
  command = plan

  variables {
    context_id = "test"
    images = {
      talos = {
        destination_path = "C:\\hyperv\\images\\talos.vhdx"
        url              = "https://factory.talos.dev/image/test/v1.12.6/hyperv-amd64.vhd.xz"
        checksum         = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        compression      = "xz"
      }
    }
  }

  assert {
    condition     = hyperv_image_file.images["talos"].url.compression == "xz"
    error_message = "url.compression should propagate to the resource"
  }

  assert {
    condition     = hyperv_image_file.images["talos"].destination_path == "C:\\hyperv\\images\\talos.vhdx"
    error_message = "destination_path should be the decompressed file's path, not the .xz path"
  }
}

# name_suffix namespaces the Hyper-V VM name and the default root VHDX so two
# contexts can share a host. Output hostnames stay unsuffixed for Talos identity.
run "name_suffix_namespaces_host_objects" {
  command = plan

  variables {
    context_id    = "test"
    name_suffix   = "-ctx1"
    talos_version = "1.12.6"
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 2
        root_disk_size = 30
      },
    ]
  }

  assert {
    condition     = hyperv_vm.instances["controlplane-1"].name == "controlplane-1-ctx1"
    error_message = "VM name should carry name_suffix after the pool index"
  }

  assert {
    condition     = hyperv_vhd.instance_root["controlplane-1"].path == "C:\\hyperv\\vhds\\controlplane-1-ctx1.vhdx"
    error_message = "Default root VHDX filename should carry name_suffix"
  }

  assert {
    condition     = local.instances[0].hostname == "controlplane-1"
    error_message = "Output hostname should stay unsuffixed"
  }
}

# DHCP VMs wait after create so controlplanes is not empty on the first apply.
run "dhcp_waits_for_guest_ipv4" {
  command = plan

  variables {
    context_id    = "test"
    talos_version = "1.12.6"
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        root_disk_size = 30
      },
    ]
  }

  assert {
    condition     = length(time_sleep.guest_ipv4) == 1
    error_message = "DHCP instances should wait for a guest IPv4"
  }
}

run "static_ipv4_skips_guest_wait" {
  command = plan

  variables {
    context_id    = "test"
    talos_version = "1.12.6"
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        ipv4           = "10.5.0.10"
        root_disk_size = 30
      },
    ]
  }

  assert {
    condition     = length(time_sleep.guest_ipv4) == 0
    error_message = "Declared ipv4 should skip the guest IP wait"
  }
}

run "guest_ipv4_timeout_zero_skips_wait" {
  command = plan

  variables {
    context_id         = "test"
    talos_version      = "1.12.6"
    guest_ipv4_timeout = "0s"
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        root_disk_size = 30
      },
    ]
  }

  assert {
    condition     = length(time_sleep.guest_ipv4) == 0
    error_message = "guest_ipv4_timeout 0s should skip the wait"
  }
}

# Any spelling of a zero duration skips the wait, not just the literal "0s".
run "guest_ipv4_timeout_compound_zero_skips_wait" {
  command = plan

  variables {
    context_id         = "test"
    talos_version      = "1.12.6"
    guest_ipv4_timeout = "0h0m0s"
    instances = [
      {
        name           = "controlplane"
        role           = "controlplane"
        count          = 1
        root_disk_size = 30
      },
    ]
  }

  assert {
    condition     = length(time_sleep.guest_ipv4) == 0
    error_message = "A zero duration in any unit should skip the wait"
  }
}

# Host-direct url-mode: runner_download false leaves the GET on the Hyper-V host.
run "url_image_host_download" {
  command = plan

  variables {
    context_id = "test"
    images = {
      talos = {
        destination_path = "C:\\hyperv\\images\\talos.vhdx"
        url              = "https://factory.talos.dev/image/test/v1.12.6/hyperv-amd64.vhdx"
        runner_download  = false
      }
    }
  }

  assert {
    condition     = hyperv_image_file.images["talos"].url.runner_download == false
    error_message = "url.runner_download false should reach the resource"
  }
}

# DVD attachment via images-map key: dvd_iso_path resolves through the
# images map's destination_path, mirroring the parent-image resolution rule.
# boot_from_dvd flips the gen 2 boot_order to lead with the DVD slot.
run "dvd_iso_install_flow" {
  command = plan

  variables {
    context_id = "test"
    images = {
      talos-iso = {
        destination_path = "C:/hyperv/iso/metal-amd64.iso"
        url              = "https://factory.talos.dev/image/test/v1.12.6/metal-amd64.iso"
        checksum         = "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
      }
    }
    instances = [
      {
        name           = "controlplane"
        count          = 1
        image          = ""
        root_disk_size = 30
        dvd_iso_path   = "talos-iso"
        boot_from_dvd  = true
        generation     = 2
        secure_boot    = false
        cpu            = 2
        memory         = 4
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances["controlplane"].dvd_drive) == 1
    error_message = "dvd_drive should have one entry when dvd_iso_path is set"
  }

  assert {
    condition     = length(hyperv_vm.instances["controlplane"].boot_order) == 2
    error_message = "boot_order should list both DVD and HDD when boot_from_dvd is true"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].boot_order[0].type == "dvd_drive"
    error_message = "boot_from_dvd=true should put dvd_drive first in boot_order"
  }
}

# DVD attached with boot_from_dvd=false: HDD leads, DVD trails. This is the
# canonical Talos install-from-ISO flow — UEFI tries HDD first (boots Talos
# once installed), falls through to DVD on a fresh disk for the initial install.
run "dvd_attached_hdd_first_uefi_fallthrough" {
  command = plan

  variables {
    context_id = "test"
    images = {
      talos-iso = {
        destination_path = "C:/hyperv/iso/metal-amd64.iso"
      }
    }
    instances = [
      {
        name          = "node"
        count         = 1
        image         = ""
        generation    = 2
        secure_boot   = false
        cpu           = 2
        memory        = 4
        dvd_iso_path  = "talos-iso"
        boot_from_dvd = false
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances["node"].boot_order) == 2
    error_message = "boot_order should list both HDD and DVD when DVD is attached"
  }

  assert {
    condition     = hyperv_vm.instances["node"].boot_order[0].type == "hard_disk_drive"
    error_message = "boot_from_dvd=false should put HDD first so UEFI tries the disk before falling through to DVD"
  }

  assert {
    condition     = hyperv_vm.instances["node"].boot_order[1].type == "dvd_drive"
    error_message = "DVD should still appear in boot_order as a fallback for fresh disks"
  }
}

# Without dvd_iso_path: dvd_drive list is empty and boot_order leads with HDD.
run "no_dvd_boots_from_disk" {
  command = plan

  variables {
    context_id = "test"
    instances = [
      {
        name        = "node"
        count       = 1
        image       = ""
        generation  = 2
        secure_boot = false
        cpu         = 1
        memory      = 2
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances["node"].dvd_drive) == 0
    error_message = "dvd_drive should be empty when dvd_iso_path is unset"
  }

  assert {
    condition     = length(hyperv_vm.instances["node"].boot_order) == 1 && hyperv_vm.instances["node"].boot_order[0].type == "hard_disk_drive"
    error_message = "Without DVD, boot_order should contain only the hard_disk_drive entry"
  }
}

# secure_boot_template propagates only when secure_boot is true on a gen 2 VM
# (Hyper-V rejects the template on gen 1 and ignores it when secure_boot=false).
run "secure_boot_template_for_windows" {
  command = plan

  variables {
    context_id = "test"
    instances = [
      {
        name                 = "win-app"
        count                = 1
        image                = ""
        generation           = 2
        secure_boot          = true
        secure_boot_template = "MicrosoftWindows"
        cpu                  = 2
        memory               = 4
      },
    ]
  }

  assert {
    condition     = hyperv_vm.instances["win-app"].secure_boot_template == "MicrosoftWindows"
    error_message = "secure_boot_template should propagate when secure_boot is true on gen 2"
  }
}

# CIDATA ISO built internally from machineconfigs: verifies both the OS ISO and
# the auto-generated CIDATA ISO attach as two DVDs at slots 1 and 2.
run "cidata_iso_built_from_machineconfigs" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://10.5.0.10:6443"
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_gateway  = "10.5.0.1"
    network_cidr     = "10.5.0.0/16"
    images = {
      talos-iso = {
        destination_path = "C:/hyperv/iso/metal-amd64.iso"
      }
    }
    instances = [
      {
        name          = "controlplane"
        role          = "controlplane"
        count         = 1
        image         = ""
        dvd_iso_path  = "talos-iso"
        boot_from_dvd = false
        generation    = 2
        secure_boot   = false
        cpu           = 2
        memory        = 4
        ipv4          = "10.5.0.10"
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances["controlplane"].dvd_drive) == 2
    error_message = "Two DVDs expected: OS ISO at slot 1, CIDATA at slot 2"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].dvd_drive[0].controller_location == 1
    error_message = "OS ISO should land at controller_location 1"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].dvd_drive[1].controller_location == 2
    error_message = "CIDATA ISO should land at controller_location 2"
  }

  assert {
    condition     = length([for entry in hyperv_vm.instances["controlplane"].boot_order : entry if entry.controller_location == 2]) == 0
    error_message = "CIDATA slot must not appear in boot_order"
  }

  assert {
    condition     = startswith(data.hyperv_iso_volume.cidata["controlplane"].files["network-config"], "version: 2\nethernets:\n  eth0:\n    addresses:\n      - 10.5.0.10/16\n")
    error_message = "Static CIDATA network-config should key the address on link eth0"
  }
}

# CIDATA without OS ISO: confirms the CIDATA ISO still lands at slot 2 when
# no dvd_iso_path is set, keeping slot mapping intentional rather than packed.
run "cidata_iso_without_os_iso" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://10.5.0.10:6443"
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_gateway  = "10.5.0.1"
    network_cidr     = "10.5.0.0/16"
    instances = [
      {
        name        = "controlplane"
        role        = "controlplane"
        count       = 1
        image       = ""
        generation  = 2
        secure_boot = false
        cpu         = 2
        memory      = 2
        ipv4        = "10.5.0.10"
      },
    ]
  }

  assert {
    condition     = length(hyperv_vm.instances["controlplane"].dvd_drive) == 1
    error_message = "Single DVD (CIDATA) expected when no dvd_iso_path is set"
  }

  assert {
    condition     = hyperv_vm.instances["controlplane"].dvd_drive[0].controller_location == 2
    error_message = "CIDATA-only still pins at slot 2; slot 1 stays empty"
  }
}

# DHCP: CIDATA network-config requests dhcp4; the machineconfig still bakes
# when cluster_endpoint is set, since the identity is known ahead of the lease.
run "dhcp_with_endpoint_bakes_dhcp4" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://talos.plant.local:6443"
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_dhcp     = true
    instances = [
      {
        name  = "controlplane"
        role  = "controlplane"
        count = 1
      },
    ]
  }

  assert {
    condition     = strcontains(data.hyperv_iso_volume.cidata["controlplane"].files["network-config"], "dhcp4: true")
    error_message = "DHCP CIDATA network-config should set dhcp4: true"
  }

  assert {
    condition     = strcontains(data.hyperv_iso_volume.cidata["controlplane"].files["network-config"], "ethernets:\n  eth0:\n    dhcp4: true")
    error_message = "DHCP CIDATA network-config should key dhcp4 on link eth0"
  }

  assert {
    condition     = contains(keys(data.hyperv_iso_volume.cidata["controlplane"].files), "user-data")
    error_message = "cluster_endpoint set should still bake user-data machineconfig"
  }

  assert {
    condition     = length(data.talos_machine_configuration.controlplane) == 1
    error_message = "One controlplane machineconfig expected when baking"
  }
}

# Empty cluster_endpoint skips the machineconfig bake; CIDATA is network-only
# until cluster/talos can apply the config once a DHCP lease exists.
run "dhcp_without_endpoint_skips_machineconfig" {
  command = plan

  variables {
    context_id      = "test"
    talos_version   = "1.12.6"
    destination_dir = "C:/hyperv/images"
    network_dhcp    = true
    instances = [
      {
        name  = "controlplane"
        role  = "controlplane"
        count = 1
      },
    ]
  }

  assert {
    condition     = talos_machine_secrets.this[0].talos_version == "v1.12.6"
    error_message = "Cluster identity must exist even when the machineconfig is not baked"
  }

  assert {
    condition     = length(data.talos_machine_configuration.controlplane) == 0
    error_message = "Empty cluster_endpoint should skip machineconfig data sources"
  }

  assert {
    condition     = !contains(keys(data.hyperv_iso_volume.cidata["controlplane"].files), "user-data")
    error_message = "CIDATA should omit user-data when the machineconfig is not baked"
  }

  assert {
    condition     = strcontains(data.hyperv_iso_volume.cidata["controlplane"].files["network-config"], "dhcp4: true")
    error_message = "DHCP CIDATA network-config should set dhcp4: true without a bake"
  }
}

# An endpoint IP no control plane uses bakes into the control planes as the shared VIP
run "controlplane_vip_baked" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://10.5.0.5:6443"
    controlplane_vip = true
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_gateway  = "10.5.0.1"
    network_cidr     = "10.5.0.0/16"
    instances = [
      {
        name  = "controlplane"
        role  = "controlplane"
        count = 1
        ipv4  = "10.5.0.10"
      },
    ]
  }

  assert {
    condition     = local.vip == "10.5.0.5"
    error_message = "VIP should be the cluster_endpoint host"
  }

  assert {
    condition     = contains(data.talos_machine_configuration.controlplane["controlplane"].config_patches, local.vip_patch)
    error_message = "Control-plane machineconfig should carry the VIP patch"
  }

  assert {
    condition     = yamldecode(local.vip_patch).machine.network.interfaces[0].vip.ip == "10.5.0.5"
    error_message = "VIP patch should set the interface vip"
  }
}

# controlplane_vip with an endpoint that is a control-plane IP fails the plan
run "controlplane_vip_rejects_node_ip" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://10.5.0.10:6443"
    controlplane_vip = true
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_gateway  = "10.5.0.1"
    network_cidr     = "10.5.0.0/16"
    instances = [
      {
        name  = "controlplane"
        role  = "controlplane"
        count = 1
        ipv4  = "10.5.0.10"
      },
    ]
  }

  expect_failures = [data.talos_machine_configuration.controlplane]
}

# Overlap validation: extra_port_forwards must not reuse an external port
# already in port_forwards. The platform-hyperv facet builds port_forwards
# (k8s/Talos APIs, gateway NodePorts) and layers operator-supplied
# extra_port_forwards (gateway.publish_ports) on top; without this gate, an
# operator picking an in-use bench port would silently override the baseline
# (e.g. clobber the worker-1 Talos API forward).
# A glob link name is rejected because Talos does not expand it.
run "network_interface_rejects_glob" {
  command = plan

  variables {
    context_id        = "test"
    network_interface = "e*"
  }

  expect_failures = [var.network_interface]
}

run "extra_port_forwards_collision_rejected" {
  command = plan

  variables {
    context_id = "test"
    port_forwards = {
      "50000" = 50000
      "50001" = 50000
    }
    extra_port_forwards = {
      "50000" = 30080
    }
  }

  expect_failures = [
    var.extra_port_forwards,
  ]
}

# Generation 1 VM: gen 1 selects the BIOS boot path. secure_boot is forced null
# in main.tf (validator rejects it on gen 1), but the mock provider doesn't
# expose computed config-on-write back during plan, so we only check generation.
run "generation_one" {
  command = plan

  variables {
    context_id = "test"
    instances = [
      {
        name       = "legacy"
        count      = 1
        image      = ""
        generation = 1
        cpu        = 1
        memory     = 2
      },
    ]
  }

  assert {
    condition     = hyperv_vm.instances["legacy"].generation == 1
    error_message = "Gen 1 VM should report generation=1"
  }
}

# Verifies that common_config_patches may hold several YAML documents
run "common_config_patches_accepts_several_documents" {
  command = plan

  variables {
    context_id       = "test"
    cluster_name     = "talos"
    cluster_endpoint = "https://10.5.0.10:6443"
    talos_version    = "1.12.6"
    destination_dir  = "C:/hyperv/images"
    network_gateway  = "10.5.0.1"
    network_cidr     = "10.5.0.0/16"
    instances = [
      {
        name  = "controlplane"
        role  = "controlplane"
        count = 1
        ipv4  = "10.5.0.10"
      },
      {
        name  = "worker"
        role  = "worker"
        count = 1
        ipv4  = "10.5.0.20"
      },
    ]
    common_config_patches = "machine: {}\n---\napiVersion: v1alpha1\nkind: RegistryAuthConfig\nname: registry.example.com\nusername: robot\npassword: secret\n"
  }
}

# Role config patches bake last into each role's machineconfig, so they win over the common and network patches
run "role_config_patches_bake_last" {
  command = plan

  variables {
    context_id                  = "test"
    cluster_name                = "talos"
    cluster_endpoint            = "https://10.5.0.10:6443"
    talos_version               = "1.12.6"
    destination_dir             = "C:/hyperv/images"
    network_gateway             = "10.5.0.1"
    network_cidr                = "10.5.0.0/16"
    common_config_patches       = "machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"
    controlplane_config_patches = "machine:\n  sysctls:\n    vm.swappiness: \"1\"\n"
    worker_config_patches       = "machine:\n  sysctls:\n    vm.swappiness: \"10\"\n"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, ipv4 = "10.5.0.20" },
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
    context_id                  = "test"
    cluster_name                = "talos"
    cluster_endpoint            = "https://10.5.0.10:6443"
    talos_version               = "1.12.6"
    destination_dir             = "C:/hyperv/images"
    network_gateway             = "10.5.0.1"
    network_cidr                = "10.5.0.0/16"
    controlplane_config_patches = "machine: {}\n---\nmachine: [unclosed"
    worker_config_patches       = "machine: [unclosed"
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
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
    context_id           = "test"
    cluster_name         = "talos"
    cluster_endpoint     = "https://10.5.0.10:6443"
    talos_version        = "1.12.6"
    destination_dir      = "C:/hyperv/images"
    network_gateway      = "10.5.0.1"
    network_cidr         = "10.5.0.0/16"
    controlplane_volumes = ["/var/mnt/cp"]
    worker_volumes       = ["/data:/var/local"]
    controlplane_disks   = [{ name = "cp-data", size = 20 }]
    worker_disks         = [{ name = "raw", device = "/dev/sdb" }, { selector = "disk.serial == 'abc'" }]
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, ipv4 = "10.5.0.10" },
      { name = "worker", role = "worker", count = 1, ipv4 = "10.5.0.20" },
    ]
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

# machine_configurations carries each baked node's rendered machineconfig, with the control-plane patches in it.
run "machine_configurations_per_baked_node" {
  command = apply

  variables {
    context_id                  = "test"
    cluster_name                = "talos"
    cluster_endpoint            = "https://10.5.0.10:6443"
    talos_version               = "1.12.6"
    destination_dir             = "C:/hyperv/images"
    network_gateway             = "10.5.0.1"
    network_cidr                = "10.5.0.0/16"
    controlplane_config_patches = "apiVersion: v1alpha1\nkind: UserVolumeConfig\nname: windsor-registry"
    instances = [
      { name = "controlplane-1", role = "controlplane", ipv4 = "10.5.0.10" },
      { name = "controlplane-2", role = "controlplane", ipv4 = "10.5.0.11" },
      { name = "controlplane-3", role = "controlplane", ipv4 = "10.5.0.12" },
      { name = "worker", role = "worker", ipv4 = "10.5.0.20" },
    ]
  }

  override_data {
    target = data.talos_machine_configuration.worker
    values = {
      machine_configuration = "version: v1alpha1\nmachine:\n  type: worker\n"
    }
  }

  assert {
    condition     = nonsensitive(keys(output.machine_configurations)) == ["controlplane-1", "controlplane-2", "controlplane-3", "worker"]
    error_message = "machine_configurations should have one entry per node name"
  }
  assert {
    condition     = nonsensitive(output.machine_configurations["worker"]) == "version: v1alpha1\nmachine:\n  type: worker\n"
    error_message = "machine_configurations should hold the worker's rendered config"
  }
  assert {
    condition     = alltrue([for c in data.talos_machine_configuration.controlplane : contains(c.config_patches, var.controlplane_config_patches)])
    error_message = "Each control plane should bake the registry volume document"
  }
}

# machine_configurations is empty without a baked machineconfig.
run "machine_configurations_empty_without_endpoint" {
  command = plan

  variables {
    context_id      = "test"
    talos_version   = "1.12.6"
    destination_dir = "C:/hyperv/images"
    network_dhcp    = true
    instances       = [{ name = "controlplane", role = "controlplane" }]
  }

  assert {
    condition     = length(nonsensitive(output.machine_configurations)) == 0
    error_message = "machine_configurations should be empty when cluster_endpoint is empty"
  }
}
