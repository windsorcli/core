mock_provider "nutanix" {
  mock_data "nutanix_cluster" {
    defaults = {
      id = "00000000-0000-0000-0000-00000000c1c1"
    }
  }
  mock_data "nutanix_subnet" {
    defaults = {
      id = "00000000-0000-0000-0000-0000000005b1"
    }
  }
  mock_resource "nutanix_image" {
    defaults = {
      id = "00000000-0000-0000-0000-00000000a1a1"
    }
  }
  mock_resource "nutanix_virtual_machine" {
    defaults = {
      id          = "00000000-0000-0000-0000-00000000b1b1"
      power_state = "ON"
    }
  }
  mock_data "nutanix_virtual_machine" {
    defaults = {
      nic_list = [{
        ip_endpoint_list = [{
          ip   = "10.10.0.21"
          type = "ASSIGNED"
        }]
      }]
    }
  }
}

mock_provider "time" {
  mock_resource "time_sleep" {}
}

variables {
  cluster_name  = "pe-1"
  subnet_name   = "vlan0"
  talos_version = "1.14.7"
  instances = [
    { name = "controlplane", role = "controlplane" },
    { name = "worker", role = "worker", cpu = 2, memory = 4, root_disk_size = 20, mac_address = "50:6b:8d:00:00:01" },
  ]
}

# Verifies the ISO URL defaults to the GitHub release and the image is an ISO from source_uri.
run "default_image" {
  command = plan

  assert {
    condition     = nutanix_image.talos.source_uri == "https://github.com/siderolabs/talos/releases/download/v1.14.7/metal-amd64.iso"
    error_message = "The default ISO URL must be the GitHub release of talos_version"
  }

  assert {
    condition     = nutanix_image.talos.image_type == "ISO_IMAGE"
    error_message = "The image must be an ISO_IMAGE"
  }
}

# Verifies image_url replaces the default URL.
run "image_url_override" {
  command = plan

  variables {
    image_url = "https://mirror.example.com/talos/metal-amd64.iso"
  }

  assert {
    condition     = nutanix_image.talos.source_uri == "https://mirror.example.com/talos/metal-amd64.iso"
    error_message = "image_url must replace the default ISO URL"
  }
}

# Verifies each VM has UEFI boot, a SATA CD-ROM, a SCSI disk, and one NIC with the default model.
run "vm_layout" {
  command = plan

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].boot_type == "UEFI"
    error_message = "VMs must boot with UEFI"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].boot_device_order_list == tolist(["DISK", "CDROM"])
    error_message = "The disk must come before the CD-ROM in the boot order"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].disk_list[0].device_properties[0].device_type == "CDROM" && nutanix_virtual_machine.instances["controlplane"].disk_list[0].device_properties[0].disk_address.adapter_type == "SATA"
    error_message = "The ISO must sit on a SATA CD-ROM"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].disk_list[1].device_properties[0].device_type == "DISK" && nutanix_virtual_machine.instances["controlplane"].disk_list[1].device_properties[0].disk_address.adapter_type == "SCSI"
    error_message = "The install disk must be a SCSI disk"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].disk_list[1].disk_size_mib == 30720
    error_message = "The default install disk must be 30 GiB"
  }

  assert {
    condition     = length(nutanix_virtual_machine.instances["controlplane"].nic_list) == 1 && nutanix_virtual_machine.instances["controlplane"].nic_list[0].model == "VIRTIO"
    error_message = "Each VM must have one VIRTIO NIC by default"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["worker"].num_vcpus_per_socket == 2 && nutanix_virtual_machine.instances["worker"].memory_size_mib == 4096 && nutanix_virtual_machine.instances["worker"].disk_list[1].disk_size_mib == 20480
    error_message = "Worker sizes must follow the instance definition"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["worker"].nic_list[0].mac_address == "50:6b:8d:00:00:01"
    error_message = "mac_address must fix the NIC MAC"
  }
}

# Verifies nic_model changes the NIC model.
run "nic_model_override" {
  command = plan

  variables {
    nic_model = "E1000"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].nic_list[0].model == "E1000"
    error_message = "nic_model must set the NIC model"
  }
}

# Verifies name_suffix reaches the VM and image names.
run "name_suffix" {
  command = plan

  variables {
    name_suffix = "-dev"
  }

  assert {
    condition     = nutanix_virtual_machine.instances["controlplane"].name == "controlplane-dev" && nutanix_image.talos.name == "talos-v1.14.7-metal-amd64-dev"
    error_message = "name_suffix must be appended to VM and image names"
  }
}

# Verifies the controlplanes and workers outputs carry the guest address.
run "outputs" {
  command = apply

  assert {
    condition     = length(output.controlplanes) == 1 && output.controlplanes[0].node == "10.10.0.21" && output.controlplanes[0].endpoint == "10.10.0.21:50000"
    error_message = "controlplanes must report the guest address and the Talos API endpoint"
  }

  assert {
    condition     = length(output.workers) == 1 && output.workers[0].hostname == "worker"
    error_message = "workers must list the worker VM"
  }

  assert {
    condition     = length(output.instances) == 2
    error_message = "instances must list every VM"
  }
}

# Verifies a missing cluster stops the plan with an error that names it.
run "missing_cluster" {
  command = plan

  override_data {
    target = data.nutanix_cluster.this
    values = {
      id = ""
    }
  }

  expect_failures = [nutanix_virtual_machine.instances]
}

# Verifies a missing subnet stops the plan with an error that names it.
run "missing_subnet" {
  command = plan

  override_data {
    target = data.nutanix_subnet.this
    values = {
      id = ""
    }
  }

  expect_failures = [nutanix_virtual_machine.instances]
}

# Verifies an empty cluster name is rejected.
run "empty_cluster_name" {
  command = plan

  variables {
    cluster_name = ""
  }

  expect_failures = [var.cluster_name]
}

# Verifies a guest with no reported address fails the apply.
run "missing_guest_address" {
  command = plan

  override_data {
    target = data.nutanix_virtual_machine.guest["controlplane"]
    values = {
      nic_list = []
    }
  }

  expect_failures = [terraform_data.guest_addresses]
}
