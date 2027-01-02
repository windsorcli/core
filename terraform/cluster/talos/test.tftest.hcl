
# Verifies that the module creates machine secrets with the correct Talos version
# and generates the necessary configuration files for cluster access using minimal configuration
run "minimal_configuration" {
  command = plan

  variables {
    context_path     = "test"
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      }
    ]
  }

  assert {
    condition     = length(local_sensitive_file.talosconfig) == 1
    error_message = "Talos config file should be generated"
  }



  assert {
    condition     = module.controlplane_bootstrap.node == "192.168.1.10"
    error_message = "controlplane_bootstrap node should match input"
  }
  assert {
    condition     = module.controlplane_bootstrap.endpoint == "https://cp1.example.com:6443"
    error_message = "controlplane_bootstrap endpoint should match input"
  }
  assert {
    condition     = length(module.controlplanes) == 0
    error_message = "No additional controlplanes should be created in minimal config"
  }
}

# Tests a full configuration with all optional variables explicitly set
run "full_configuration" {
  command = plan

  variables {
    cluster_name                = "test-cluster"
    cluster_endpoint            = "https://test.example.com:6443"
    kubernetes_version          = "1.34.1"
    talos_version               = "1.13.13"
    common_config_patches       = <<-EOT
      machine:
        network:
          nameservers:
            - 8.8.8.8
    EOT
    controlplane_config_patches = <<-EOT
      machine:
        controlplane:
          extraArgs:
            - "--enable-admission-plugins=NodeRestriction"
    EOT
    worker_config_patches       = <<-EOT
      machine:
        kubelet:
          extraArgs:
            - "--max-pods=110"
    EOT
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
        disk_selector = {
          name = "/dev/sda"
        }
        wipe_disk = true
      }
    ]
    workers = [
      {
        hostname = "worker1"
        endpoint = "https://worker1.example.com:6443"
        node     = "192.168.1.20"
        disk_selector = {
          name = "/dev/sdb"
        }
        wipe_disk = false
      }
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.node == "192.168.1.10"
    error_message = "controlplane_bootstrap node should match input"
  }
  assert {
    condition     = module.controlplane_bootstrap.endpoint == "https://cp1.example.com:6443"
    error_message = "controlplane_bootstrap endpoint should match input"
  }
  assert {
    condition     = length(module.controlplanes) == 0
    error_message = "No additional controlplanes should be created in this config"
  }
  assert {
    condition     = length(module.workers) == 1
    error_message = "Should create one worker"
  }
  assert {
    condition     = module.workers[0].node == "192.168.1.20"
    error_message = "Worker node should match input"
  }
  assert {
    condition     = module.workers[0].endpoint == "https://worker1.example.com:6443"
    error_message = "Worker endpoint should match input"
  }
}

# Tests the creation of a multi-node cluster with both control planes and workers,
# ensuring proper configuration for each node type
run "multi_node_configuration" {
  command = plan

  variables {
    cluster_name       = "test-cluster"
    cluster_endpoint   = "https://test.example.com:6443"
    kubernetes_version = "1.34.1"
    talos_version      = "1.13.13"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      },
      {
        hostname = "cp2"
        endpoint = "https://cp2.example.com:6443"
        node     = "192.168.1.11"
      }
    ]
    workers = [
      {
        hostname = "worker1"
        endpoint = "https://worker1.example.com:6443"
        node     = "192.168.1.20"
      }
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.node == "192.168.1.10"
    error_message = "controlplane_bootstrap node should match first input"
  }
  assert {
    condition     = module.controlplane_bootstrap.endpoint == "https://cp1.example.com:6443"
    error_message = "controlplane_bootstrap endpoint should match first input"
  }
  assert {
    condition     = length(module.controlplanes) == 1
    error_message = "Should create one additional control plane"
  }
  assert {
    condition     = module.controlplanes[0].node == "192.168.1.11"
    error_message = "Second controlplane node should match input"
  }
  assert {
    condition     = module.controlplanes[0].endpoint == "https://cp2.example.com:6443"
    error_message = "Second controlplane endpoint should match input"
  }
  assert {
    condition     = length(module.workers) == 1
    error_message = "Should create one worker"
  }
  assert {
    condition     = module.workers[0].node == "192.168.1.20"
    error_message = "Worker node should match input"
  }
  assert {
    condition     = module.workers[0].endpoint == "https://worker1.example.com:6443"
    error_message = "Worker endpoint should match input"
  }
}

# Verifies that an endpoint IP no control plane uses becomes the shared VIP on the given interface
run "vip_inferred_from_endpoint" {
  command = plan

  variables {
    cluster_endpoint = "https://10.0.0.5:6443"
    vip_interface = {
      deviceSelector = { physical = true }
      dhcp           = true
    }
    controlplanes = [
      { endpoint = "10.0.0.10:50000", node = "10.0.0.10" },
      { endpoint = "10.0.0.11:50000", node = "10.0.0.11" },
    ]
  }

  assert {
    condition     = local.vip == "10.0.0.5"
    error_message = "VIP should be the cluster_endpoint host"
  }
  assert {
    condition     = yamldecode(local.vip_patch).machine.network.interfaces[0].vip.ip == "10.0.0.5"
    error_message = "VIP patch should set the interface vip"
  }
  assert {
    condition     = yamldecode(local.vip_patch).machine.network.interfaces[0].deviceSelector.physical == true
    error_message = "VIP patch should keep the interface deviceSelector"
  }
  assert {
    condition     = yamldecode(local.vip_patch).machine.network.interfaces[0].dhcp == true
    error_message = "VIP patch should keep the interface dhcp setting"
  }
}

# Verifies that vip_interface with an endpoint that is a control-plane address fails the plan
run "vip_rejects_controlplane_ip" {
  command = plan

  variables {
    cluster_endpoint = "https://10.0.0.10:6443"
    vip_interface    = { deviceSelector = { physical = true } }
    controlplanes    = [{ endpoint = "10.0.0.10:50000", node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Verifies that no VIP is configured without vip_interface
run "vip_skipped_without_interface_or_ip" {
  command = plan

  variables {
    cluster_endpoint = "https://10.0.0.5:6443"
    controlplanes    = [{ endpoint = "10.0.0.10:50000", node = "10.0.0.10" }]
  }

  assert {
    condition     = local.vip == ""
    error_message = "No VIP should be configured without vip_interface"
  }
}

# Verifies that vip_interface with a hostname endpoint fails the plan
run "vip_rejects_hostname" {
  command = plan

  variables {
    cluster_endpoint = "https://api.example.com:6443"
    vip_interface    = { deviceSelector = { physical = true } }
    controlplanes    = [{ endpoint = "10.0.0.10:50000", node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Verifies that no configuration files are generated when context_path is empty,
# preventing unnecessary file creation in the root directory
run "no_config_files" {
  command = plan

  variables {
    context_path       = ""
    cluster_name       = "test-cluster"
    cluster_endpoint   = "https://test.example.com:6443"
    kubernetes_version = "1.34.1"
    talos_version      = "1.13.13"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      }
    ]
    workers = []
  }

  assert {
    condition     = length(local_sensitive_file.talosconfig) == 0
    error_message = "No Talos config file should be generated without context path"
  }


}

# Verifies instance_id flows through to each node's machine module.
run "instance_id_propagates" {
  command = plan

  variables {
    cluster_name       = "test-cluster"
    cluster_endpoint   = "https://test.example.com:6443"
    kubernetes_version = "1.34.1"
    talos_version      = "1.13.13"
    controlplanes = [
      {
        hostname    = "cp1"
        endpoint    = "https://cp1.example.com:6443"
        node        = "192.168.1.10"
        instance_id = "container-abc123"
      }
    ]
    workers = [
      {
        hostname    = "worker1"
        endpoint    = "https://worker1.example.com:6443"
        node        = "192.168.1.20"
        instance_id = "container-def456"
      }
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.instance_id == "container-abc123"
    error_message = "controlplane_bootstrap should receive the controlplane's instance_id"
  }
  assert {
    condition     = module.workers[0].instance_id == "container-def456"
    error_message = "worker module should receive the worker's instance_id"
  }
}

# Verifies that a node's install_image reaches its machine module and other nodes use the installer at talos_version
run "install_image_propagates" {
  command = plan

  variables {
    talos_version = "1.14.7"
    controlplanes = [
      {
        endpoint      = "10.0.0.10:50000"
        node          = "10.0.0.10"
        install_image = "factory.talos.dev/metal-installer/abc123:v1.14.7"
      },
      {
        endpoint = "10.0.0.11:50000"
        node     = "10.0.0.11"
      }
    ]
    workers = [
      {
        endpoint      = "10.0.0.20:50000"
        node          = "10.0.0.20"
        install_image = "factory.talos.dev/metal-installer/def456:v1.14.7"
      }
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.install_image == "factory.talos.dev/metal-installer/abc123:v1.14.7"
    error_message = "controlplane_bootstrap should receive the controlplane's install_image"
  }
  assert {
    condition     = module.controlplanes[0].install_image == "factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.14.7"
    error_message = "A controlplane without install_image should use the stock installer"
  }
  assert {
    condition     = module.workers[0].install_image == "factory.talos.dev/metal-installer/def456:v1.14.7"
    error_message = "worker module should receive the worker's install_image"
  }
}

# Verifies that a node's overlay installs from its schematic's metal installer and install_image wins over it
run "overlay_selects_metal_installer" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.overlay["rpi_5"]
    override_during = plan
    values = {
      id = "rpi5abc"
    }
  }

  override_resource {
    target          = talos_image_factory_schematic.overlay["rpi_generic"]
    override_during = plan
    values = {
      id = "rpigen"
    }
  }

  variables {
    talos_version = "1.14.7"
    controlplanes = [
      {
        endpoint = "10.0.0.10:50000"
        node     = "10.0.0.10"
        overlay  = { name = "rpi_5", image = "siderolabs/sbc-raspberrypi" }
      },
      {
        endpoint      = "10.0.0.11:50000"
        node          = "10.0.0.11"
        overlay       = { name = "rpi_5", image = "siderolabs/sbc-raspberrypi" }
        install_image = "factory.talos.dev/metal-installer/custom:v1.14.7"
      }
    ]
    workers = [
      {
        endpoint = "10.0.0.20:50000"
        node     = "10.0.0.20"
        overlay  = { name = "rpi_generic", image = "siderolabs/sbc-raspberrypi" }
      },
      {
        endpoint = "10.0.0.21:50000"
        node     = "10.0.0.21"
      }
    ]
  }

  assert {
    condition     = length(talos_image_factory_schematic.overlay) == 2
    error_message = "Should create one schematic per distinct overlay"
  }
  assert {
    condition     = yamldecode(talos_image_factory_schematic.overlay["rpi_5"].schematic).overlay == { name = "rpi_5", image = "siderolabs/sbc-raspberrypi" }
    error_message = "The schematic should hold the node's overlay"
  }
  assert {
    condition     = module.controlplane_bootstrap.install_image == "factory.talos.dev/metal-installer/rpi5abc:v1.14.7"
    error_message = "A node with an overlay should use the metal installer of its schematic"
  }
  assert {
    condition     = module.controlplanes[0].install_image == "factory.talos.dev/metal-installer/custom:v1.14.7"
    error_message = "install_image should win over the overlay"
  }
  assert {
    condition     = module.workers[0].install_image == "factory.talos.dev/metal-installer/rpigen:v1.14.7"
    error_message = "Each overlay should use its own schematic"
  }
  assert {
    condition     = module.workers[1].install_image == "factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.14.7"
    error_message = "A node without an overlay or install_image should use the stock installer"
  }
}

# Verifies that role and node config patches may hold several documents and apply after the common and module patches
run "role_and_node_config_patches_apply_last" {
  command = plan

  variables {
    common_config_patches       = "machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"
    controlplane_config_patches = "machine:\n  sysctls:\n    vm.swappiness: \"1\"\n---\napiVersion: v1alpha1\nkind: VolumeConfig\nname: IMAGECACHE\n"
    worker_config_patches       = "machine:\n  sysctls:\n    vm.swappiness: \"10\"\n"
    controlplane_volumes        = ["/var/mnt/local"]
    worker_volumes              = ["/var/mnt/local"]
    controlplanes = [
      {
        endpoint       = "10.0.0.10:50000"
        node           = "10.0.0.10"
        config_patches = "apiVersion: v1alpha1\nkind: VolumeConfig\nname: EPHEMERAL\nprovisioning:\n  diskSelector:\n    match: \"!system_disk\"\n---\nmachine:\n  sysctls:\n    vm.dirty_ratio: \"5\"\n"
      }
    ]
    workers = [
      {
        endpoint = "10.0.0.20:50000"
        node     = "10.0.0.20"
      }
    ]
  }

  assert {
    condition     = length(local.controlplane_config_patches[0]) == 4 && local.controlplane_config_patches[0][0] == var.common_config_patches && local.controlplane_config_patches[0][2] == var.controlplane_config_patches && local.controlplane_config_patches[0][3] == var.controlplanes[0].config_patches
    error_message = "A control plane's role, then node patches should come after the common and module patches"
  }
  assert {
    condition     = length(local.worker_config_patches[0]) == 3 && local.worker_config_patches[0][0] == var.common_config_patches && local.worker_config_patches[0][2] == var.worker_config_patches
    error_message = "A worker's role patches should come after the common and module patches"
  }
}

# Verifies that the newest Kubernetes minor of a Talos minor is accepted, with any patch and a leading v
run "newest_supported_kubernetes" {
  command = plan

  variables {
    talos_version      = "1.13.13"
    kubernetes_version = "v1.36.99"
    controlplanes      = [{ node = "10.0.0.10" }]
  }

  assert {
    condition     = local.kubernetes_range == { min = "1.31", max = "1.36" } && local.kubernetes_supported
    error_message = "Talos 1.13 should support Kubernetes 1.36"
  }
}

# Verifies that the oldest Kubernetes minor of a Talos minor is accepted
run "oldest_supported_kubernetes" {
  command = plan

  variables {
    talos_version      = "1.13.13"
    kubernetes_version = "1.31.0"
    controlplanes      = [{ node = "10.0.0.10" }]
  }

  assert {
    condition     = local.kubernetes_supported
    error_message = "Talos 1.13 should support Kubernetes 1.31"
  }
}

# Verifies that a Kubernetes minor above the range of the Talos minor is rejected
run "kubernetes_above_range_rejected" {
  command = plan

  variables {
    talos_version      = "1.13.13"
    kubernetes_version = "1.37.4"
    controlplanes      = [{ node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Verifies that a Kubernetes minor below the range of the Talos minor is rejected
run "kubernetes_below_range_rejected" {
  command = plan

  variables {
    talos_version      = "1.13.13"
    kubernetes_version = "1.30.9"
    controlplanes      = [{ node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Verifies that a Talos minor with no entry in versions.json is rejected
run "unknown_talos_minor_rejected" {
  command = plan

  variables {
    talos_version = "1.10.1"
    controlplanes = [{ node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Verifies that a node's network patch applies before the role patches, so a role patch can replace its values
run "network_patch_applies_before_role_patches" {
  command = plan

  variables {
    common_config_patches       = "machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"
    controlplane_config_patches = "machine:\n  network:\n    nameservers: [9.9.9.9]\n"
    worker_config_patches       = "machine:\n  network:\n    nameservers: [9.9.9.9]\n"
    controlplanes = [
      {
        endpoint      = "10.0.0.10:50000"
        node          = "10.0.0.10"
        network_patch = "machine:\n  network:\n    nameservers: [1.1.1.1]\n"
      }
    ]
    workers = [
      {
        endpoint      = "10.0.0.20:50000"
        node          = "10.0.0.20"
        network_patch = "machine:\n  network:\n    nameservers: [8.8.8.8]\n"
      }
    ]
  }

  assert {
    condition     = local.controlplane_config_patches[0] == [var.common_config_patches, var.controlplanes[0].network_patch, var.controlplane_config_patches]
    error_message = "A control plane's network patch should come after the common patches and before the role patches"
  }
  assert {
    condition     = local.worker_config_patches[0] == [var.common_config_patches, var.workers[0].network_patch, var.worker_config_patches]
    error_message = "A worker's network patch should come after the common patches and before the role patches"
  }
}

# Verifies that a malformed network patch is rejected
run "network_patch_rejects_malformed_document" {
  command = plan
  expect_failures = [
    var.controlplanes,
    var.workers,
  ]

  variables {
    controlplanes = [
      {
        endpoint      = "10.0.0.10:50000"
        node          = "10.0.0.10"
        network_patch = "not: valid: yaml: ["
      }
    ]
    workers = [
      {
        endpoint      = "10.0.0.20:50000"
        node          = "10.0.0.20"
        network_patch = "not: valid: yaml: ["
      }
    ]
  }
}

# Verifies that a malformed document in role or node config patches is rejected
run "role_and_node_config_patches_reject_malformed_document" {
  command = plan
  expect_failures = [
    var.controlplane_config_patches,
    var.worker_config_patches,
    var.controlplanes,
  ]

  variables {
    controlplane_config_patches = "machine: {}\n---\nnot: valid: yaml: ["
    worker_config_patches       = "machine: {}\n---\nnot: valid: yaml: ["
    controlplanes = [
      {
        endpoint       = "10.0.0.10:50000"
        node           = "10.0.0.10"
        config_patches = "machine: {}\n---\nnot: valid: yaml: ["
      }
    ]
  }
}

# Verifies that a worker list mixing nodes with and without disks plans, and each node gets its own volumes
run "disks_mixed_across_nodes" {
  command = plan

  variables {
    controlplanes = [
      {
        endpoint = "10.0.0.10:50000"
        node     = "10.0.0.10"
      }
    ]
    workers = [
      {
        endpoint = "10.0.0.20:50000"
        node     = "10.0.0.20"
        disks = [
          { name = "data-1", selector = "disk.transport == 'usb'" },
          { name = "raw", device = "/dev/sdc" },
          { name = "sized", size = 100 },
        ]
      },
      {
        endpoint = "10.0.0.21:50000"
        node     = "10.0.0.21"
      }
    ]
  }

  assert {
    condition     = length(local.worker_block_docs[0]) == 3 && length(local.worker_block_docs[1]) == 0
    error_message = "Each worker should get a volume per disk it lists"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][0]).provisioning.diskSelector.match == "disk.transport == 'usb'"
    error_message = "A selector disk should use its selector"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][1]).volumeType == "disk" && yamldecode(local.worker_block_docs[0][1]).provisioning.diskSelector.match == "disk.dev_path == '/dev/sdc'"
    error_message = "A device disk should be a whole-disk volume pinned to its dev_path"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][2]).provisioning.diskSelector.match == "!system_disk && disk.size == 100u * GB"
    error_message = "A size-only disk should use the size-based selector"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][0]).provisioning.maxSize == "100%" && yamldecode(local.worker_block_docs[0][2]).provisioning.maxSize == "100%"
    error_message = "Selector and size-only disks should be partitions sized to fill the disk"
  }
  assert {
    condition     = !can(yamldecode(local.worker_block_docs[0][1]).provisioning.maxSize)
    error_message = "A device disk should carry no size, which Talos rejects for whole-disk volumes"
  }
}

# Verifies that all input validation rules are enforced simultaneously, ensuring that
# invalid values for kubernetes_version, talos_version, cluster_name,
# cluster_endpoint, and YAML configs are properly caught and reported
run "multiple_invalid_inputs" {
  command = plan
  expect_failures = [
    var.kubernetes_version,
    var.talos_version,
    var.cluster_name,
    var.cluster_endpoint,
    var.common_config_patches,
    var.controlplane_config_patches,
    var.worker_config_patches,
    var.controlplanes,
    var.workers,
  ]
  variables {
    kubernetes_version          = "v1.34"
    talos_version               = "v1.10.1"
    cluster_name                = ""
    cluster_endpoint            = "http://localhost:6443"
    common_config_patches       = "not: valid: yaml: ["
    controlplane_config_patches = "not: valid: yaml: ["
    worker_config_patches       = "not: valid: yaml: ["
    controlplanes = [
      {
        endpoint       = "http://localhost:6443"
        node           = "192.168.1.10"
        config_patches = "not: valid: yaml: ["
      }
    ]
    workers = [
      {
        endpoint       = "http://localhost:6443"
        node           = "192.168.1.20"
        config_patches = "not: valid: yaml: ["
      }
    ]
  }
}

# Verifies that common_config_patches may hold several YAML documents
run "common_config_patches_accepts_several_documents" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      }
    ]
    common_config_patches = "machine:\n  install:\n    wipe: true\n---\napiVersion: v1alpha1\nkind: RegistryMirrorConfig\nname: docker.io\nendpoints:\n  - url: https://registry.example.com\n"
  }
}

# Verifies that a malformed document in common_config_patches is rejected
run "common_config_patches_rejects_malformed_document" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      }
    ]
    common_config_patches = "machine: {}\n---\nkind: [unclosed\n"
  }

  expect_failures = [var.common_config_patches]
}

# Verifies that each node's disks become UserVolumeConfig docs
run "block_docs_follow_node_disks" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
        disks    = [{ name = "data", selector = "disk.serial == 'abc'" }]
      }
    ]
    workers = [
      {
        hostname = "worker1"
        endpoint = "https://worker1.example.com:6443"
        node     = "192.168.1.20"
        disks    = [{ name = "longhorn", size = 30 }]
      }
    ]
  }

  assert {
    condition     = yamldecode(local.controlplane_block_docs[0][0]).provisioning.diskSelector.match == "disk.serial == 'abc'"
    error_message = "A disk with a selector should use that selector"
  }
  assert {
    condition     = yamldecode(local.controlplane_block_docs[0][0]).provisioning.maxSize == "100%"
    error_message = "A control plane selector disk should be a partition sized to fill the disk"
  }
  assert {
    condition     = length(local.worker_block_docs[0]) == 1
    error_message = "A worker with one disk should get one UserVolumeConfig doc"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][0]).provisioning.diskSelector.match == "!system_disk && disk.size == 30u * GB"
    error_message = "A size-only disk should get a size-based disk selector"
  }
}

# Verifies that volume_quota turns on project quotas for filesystem volumes only
run "block_docs_project_quota_on" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    volume_quota     = true
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
        disks    = [{ name = "data", selector = "disk.serial == 'abc'" }, { name = "raw", device = "/dev/sdb" }]
      }
    ]
    workers = [
      {
        hostname = "worker1"
        endpoint = "https://worker1.example.com:6443"
        node     = "192.168.1.20"
        disks    = [{ name = "longhorn", size = 30 }]
      }
    ]
  }

  assert {
    condition     = yamldecode(local.controlplane_block_docs[0][0]).filesystem.projectQuotaSupport == true
    error_message = "A control plane filesystem volume should enable project quotas"
  }
  assert {
    condition     = yamldecode(local.worker_block_docs[0][0]).filesystem.projectQuotaSupport == true
    error_message = "A worker filesystem volume should enable project quotas"
  }
  assert {
    condition     = !contains(keys(yamldecode(local.controlplane_block_docs[0][1])), "filesystem")
    error_message = "A raw block disk should have no filesystem and no project quota setting"
  }
}

# Verifies that project quotas stay off by default
run "block_docs_project_quota_off" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
        disks    = [{ name = "data", selector = "disk.serial == 'abc'" }]
      }
    ]
    workers = []
  }

  assert {
    condition     = yamldecode(local.controlplane_block_docs[0][0]).filesystem.projectQuotaSupport == false
    error_message = "A filesystem volume should disable project quotas when volume_quota is false"
  }
}

# Verifies that nodes without disks get no UserVolumeConfig docs
run "block_docs_empty_without_node_disks" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      {
        hostname = "cp1"
        endpoint = "https://cp1.example.com:6443"
        node     = "192.168.1.10"
      }
    ]
    workers = [
      {
        hostname = "worker1"
        endpoint = "https://worker1.example.com:6443"
        node     = "192.168.1.20"
      }
    ]
  }

  assert {
    condition     = length(local.controlplane_block_docs[0]) == 0 && length(local.worker_block_docs[0]) == 0
    error_message = "Nodes without disks should get no UserVolumeConfig docs"
  }
}

# Upgrade resources cover the bootstrap control plane, the other control planes and every worker.
run "upgrade_resources_per_node" {
  command = plan

  variables {
    context_path     = "test"
    cluster_endpoint = "https://test.example.com:6443"
    talos_version    = "1.14.7"
    controlplanes = [
      { endpoint = "cp1:50000", node = "192.168.1.10" },
      { endpoint = "cp2:50000", node = "192.168.1.11" },
    ]
    workers = [
      { endpoint = "w1:50000", node = "192.168.1.20" },
    ]
  }

  assert {
    condition     = length(terraform_data.upgrade_bootstrap) == 1
    error_message = "One bootstrap control plane upgrade expected"
  }
  assert {
    condition     = length(terraform_data.upgrade_controlplane) == 1
    error_message = "One non-bootstrap control plane upgrade expected"
  }
  assert {
    condition     = length(terraform_data.upgrade_worker) == 1
    error_message = "One worker upgrade expected"
  }
  assert {
    condition     = terraform_data.upgrade_bootstrap[0].triggers_replace[0] == "factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.14.7"
    error_message = "Upgrade must trigger on the installer image for talos_version"
  }
}

# upgrade_nodes = false leaves the upgrade to cluster/talos/extensions.
run "upgrade_disabled" {
  command = plan

  variables {
    context_path     = "test"
    cluster_endpoint = "https://test.example.com:6443"
    upgrade_nodes    = false
    controlplanes = [
      { endpoint = "cp1:50000", node = "192.168.1.10" },
    ]
    workers = [
      { endpoint = "w1:50000", node = "192.168.1.20" },
    ]
  }

  assert {
    condition     = length(terraform_data.upgrade_bootstrap) + length(terraform_data.upgrade_controlplane) + length(terraform_data.upgrade_worker) == 0
    error_message = "No upgrade resources expected when upgrade_nodes is false"
  }
}

# A node's own installer image, such as a board overlay or a mirror, is the upgrade target.
run "upgrade_uses_node_install_image" {
  command = plan

  variables {
    context_path     = "test"
    cluster_endpoint = "https://test.example.com:6443"
    talos_version    = "1.14.7"
    controlplanes = [
      { endpoint = "cp1:50000", node = "192.168.1.10" },
    ]
    workers = [
      { endpoint = "w1:50000", node = "192.168.1.20", install_image = "registry.example.com/installer:v1.14.7" },
    ]
  }

  assert {
    condition     = terraform_data.upgrade_worker[0].triggers_replace[0] == "registry.example.com/installer:v1.14.7"
    error_message = "Worker upgrade must use the node install_image"
  }
  assert {
    condition     = terraform_data.upgrade_bootstrap[0].triggers_replace[0] == "factory.talos.dev/metal-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.14.7"
    error_message = "A node without an install image upgrades to the stock installer"
  }
}

run "upgrade_timeout_rejects_bad_duration" {
  command = plan

  variables {
    context_path     = "test"
    cluster_endpoint = "https://test.example.com:6443"
    upgrade_timeout  = "fifteen"
    controlplanes = [
      { endpoint = "cp1:50000", node = "192.168.1.10" },
    ]
  }

  expect_failures = [var.upgrade_timeout]
}

run "upgrade_offline_timeout_rejects_bad_duration" {
  command = plan

  variables {
    context_path            = "test"
    cluster_endpoint        = "https://test.example.com:6443"
    upgrade_offline_timeout = "soon"
    controlplanes = [
      { endpoint = "cp1:50000", node = "192.168.1.10" },
    ]
  }

  expect_failures = [var.upgrade_offline_timeout]
}

# A node without an endpoint dials its node address.
run "endpoint_defaults_to_node" {
  command = plan

  variables {
    context_path = "test"
    controlplanes = [
      { node = "192.168.1.10" },
    ]
    workers = [
      { node = "192.168.1.20" },
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.endpoint == "192.168.1.10"
    error_message = "controlplane endpoint should default to node"
  }

  assert {
    condition     = module.workers[0].endpoint == "192.168.1.20"
    error_message = "worker endpoint should default to node"
  }
}

# Verifies that each node installs from its platform's installer and an overlay wins over the platform
run "platform_selects_installer" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.overlay["rpi_generic"]
    override_during = plan
    values = {
      id = "rpigen"
    }
  }

  variables {
    talos_version      = "1.14.6"
    platform           = "nocloud"
    talos_schematic_id = "abc"
    controlplanes = [
      {
        endpoint = "10.0.0.10:50000"
        node     = "10.0.0.10"
      }
    ]
    workers = [
      {
        endpoint = "10.0.0.20:50000"
        node     = "10.0.0.20"
        platform = "metal"
        overlay  = { name = "rpi_generic", image = "siderolabs/sbc-raspberrypi" }
      },
      {
        endpoint = "10.0.0.21:50000"
        node     = "10.0.0.21"
        platform = "metal"
      }
    ]
  }

  assert {
    condition     = module.controlplane_bootstrap.install_image == "factory.talos.dev/nocloud-installer/abc:v1.14.6"
    error_message = "A node without its own platform should use var.platform's installer and var.talos_schematic_id"
  }
  assert {
    condition     = module.workers[0].install_image == "factory.talos.dev/metal-installer/rpigen:v1.14.6"
    error_message = "A node with an overlay should use the metal installer of its overlay schematic"
  }
  assert {
    condition     = module.workers[1].install_image == "factory.talos.dev/metal-installer/abc:v1.14.6"
    error_message = "A node's platform should replace var.platform"
  }
  assert {
    condition     = terraform_data.upgrade_worker[1].triggers_replace[0] == "factory.talos.dev/metal-installer/abc:v1.14.6"
    error_message = "A node should upgrade to its platform's installer"
  }
}

# Verifies that an unknown node platform is rejected
run "platform_rejects_unknown_value" {
  command = plan

  variables {
    controlplanes = [
      {
        node     = "10.0.0.10"
        platform = "aws"
      }
    ]
  }

  expect_failures = [var.controlplanes]
}

# Verifies that nodes which already hold a config take the full render, signed by the supplied secrets
run "supplied_secrets_apply_rendered_config" {
  command = plan

  override_data {
    target = data.talos_client_configuration.this
    values = { talos_config = "dummy" }
  }
  override_data {
    target = module.controlplane_bootstrap.data.talos_machine_configuration.this
    values = { machine_configuration = "version: v1alpha1\n" }
  }
  override_data {
    target = module.workers[0].data.talos_machine_configuration.this
    values = { machine_configuration = "version: v1alpha1\n" }
  }

  variables {
    skip_machine_config_apply = false
    machine_secrets = {
      certs = {
        etcd               = { cert = "dummy", key = "dummy" }
        k8s                = { cert = "dummy", key = "dummy" }
        k8s_aggregator     = { cert = "dummy", key = "dummy" }
        k8s_serviceaccount = { key = "dummy" }
        os                 = { cert = "dummy", key = "dummy" }
      }
      cluster    = { id = "dummy", secret = "dummy" }
      secrets    = { bootstrap_token = "dummy", secretbox_encryption_secret = "dummy" }
      trustdinfo = { token = "dummy" }
    }
    client_configuration = {
      ca_certificate     = "dummy"
      client_certificate = "dummy"
      client_key         = "dummy"
    }
    common_config_patches = "machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"
    controlplanes = [
      {
        hostname       = "cp1"
        node           = "10.0.0.10"
        endpoint       = "192.0.2.77:40000"
        config_patches = "machine:\n  network:\n    nameservers:\n      - 10.0.0.1\n"
      }
    ]
    workers = [
      {
        hostname       = "w1"
        node           = "10.0.0.20"
        endpoint       = "192.0.2.77:40100"
        config_patches = "machine:\n  network:\n    nameservers:\n      - 10.0.0.1\n"
      }
    ]
  }

  assert {
    condition     = length(talos_machine_secrets.this) == 0
    error_message = "Supplied machine_secrets should leave talos_machine_secrets uncreated"
  }
  assert {
    condition     = nonsensitive(local.machine_secrets.cluster.id == "dummy" && local.client_configuration.client_key == "dummy")
    error_message = "The nodes should be configured with the supplied secrets"
  }
  assert {
    condition     = nonsensitive(local.skip_machine_config_apply) == false
    error_message = "skip_machine_config_apply = false should apply the config beside supplied secrets"
  }
  assert {
    condition     = join("|", local.controlplane_config_patches[0]) == join("|", [var.common_config_patches, var.controlplanes[0].config_patches])
    error_message = "A control plane should take the common patches, then its own network patch"
  }
  assert {
    condition     = join("|", local.worker_config_patches[0]) == join("|", [var.common_config_patches, var.workers[0].config_patches])
    error_message = "A worker should take the common patches, then its own network patch"
  }
  assert {
    condition     = module.controlplane_bootstrap.endpoint == "192.0.2.77:40000" && module.controlplane_bootstrap.node == "10.0.0.10"
    error_message = "The config apply should dial the forwarded endpoint for the node address"
  }
}

# Verifies that supplied secrets skip the config apply when skip_machine_config_apply is unset
run "supplied_secrets_skip_apply_by_default" {
  command = plan

  override_data {
    target = data.talos_client_configuration.this
    values = { talos_config = "dummy" }
  }
  override_data {
    target = module.controlplane_bootstrap.data.talos_machine_configuration.this
    values = { machine_configuration = "version: v1alpha1\n" }
  }

  variables {
    machine_secrets      = { cluster = { id = "dummy", secret = "dummy" }, secrets = { bootstrap_token = "dummy", secretbox_encryption_secret = "dummy" }, trustdinfo = { token = "dummy" }, certs = { etcd = { cert = "dummy", key = "dummy" }, k8s = { cert = "dummy", key = "dummy" }, k8s_aggregator = { cert = "dummy", key = "dummy" }, k8s_serviceaccount = { key = "dummy" }, os = { cert = "dummy", key = "dummy" } } }
    client_configuration = { ca_certificate = "dummy", client_certificate = "dummy", client_key = "dummy" }
    controlplanes        = [{ node = "10.0.0.10" }]
  }

  assert {
    condition     = nonsensitive(local.skip_machine_config_apply) == true
    error_message = "Supplied machine_secrets should skip the config apply when skip_machine_config_apply is null"
  }
}

# Verifies that one API server readiness check follows the control planes
run "apiserver_ready_follows_controlplanes" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    controlplanes = [
      { hostname = "cp1", endpoint = "https://cp1.example.com:6443", node = "192.168.1.10" },
      { hostname = "cp2", endpoint = "https://cp2.example.com:6443", node = "192.168.1.11" },
      { hostname = "cp3", endpoint = "https://cp3.example.com:6443", node = "192.168.1.12" },
    ]
  }

  assert {
    condition     = length(terraform_data.apiserver_ready) == 1
    error_message = "A cluster with control planes should get one API server readiness check"
  }
}

# Verifies that one bootstrap manifest sync per cluster follows the Kubernetes and Talos versions
run "bootstrap_manifests_follow_versions" {
  command = plan

  variables {
    cluster_name       = "test-cluster"
    cluster_endpoint   = "https://test.example.com:6443"
    kubernetes_version = "v1.36.8"
    talos_version      = "1.13.13"
    controlplanes = [
      { hostname = "cp1", endpoint = "https://cp1.example.com:6443", node = "192.168.1.10" },
      { hostname = "cp2", endpoint = "https://cp2.example.com:6443", node = "192.168.1.11" },
      { hostname = "cp3", endpoint = "https://cp3.example.com:6443", node = "192.168.1.12" },
    ]
  }

  assert {
    condition     = length(terraform_data.bootstrap_manifests) == 1
    error_message = "A cluster should get one bootstrap manifest sync"
  }

  assert {
    condition     = terraform_data.bootstrap_manifests[0].triggers_replace[0] == "1.36.8" && terraform_data.bootstrap_manifests[0].triggers_replace[1] == "1.13.13"
    error_message = "The sync must be replaced when the Kubernetes or Talos version changes"
  }
}

# The sync still runs when cluster/talos/extensions owns the node upgrade.
run "bootstrap_manifests_without_node_upgrades" {
  command = plan

  variables {
    cluster_name     = "test-cluster"
    cluster_endpoint = "https://test.example.com:6443"
    upgrade_nodes    = false
    controlplanes = [
      { hostname = "cp1", endpoint = "https://cp1.example.com:6443", node = "192.168.1.10" },
    ]
  }

  assert {
    condition     = length(terraform_data.bootstrap_manifests) == 1
    error_message = "upgrade_nodes false must not disable the bootstrap manifest sync"
  }
}

# Verifies that no node changes and no secret is made without registry_enabled
run "registry_off_by_default" {
  command = plan

  variables {
    controlplanes = [{ node = "10.0.0.10" }]
    workers       = [{ node = "10.0.0.20" }]
  }

  assert {
    condition     = length(local.controlplane_config_patches[0]) == 0 && length(local.worker_config_patches[0]) == 0
    error_message = "The registry should add no config patch when it is off"
  }
  assert {
    condition     = length(random_password.registry) + length(tls_private_key.registry) + length(tls_locally_signed_cert.registry) == 0
    error_message = "The registry should create no password or certificate when it is off"
  }
  assert {
    condition     = output.registry_password == null
    error_message = "registry_password should be null when the registry is off"
  }
}

# Verifies the static pod, its files, and the trust documents of each node. The values are invented.
run "registry_on_each_controlplane" {
  command = plan

  override_resource {
    target          = random_password.registry
    override_during = plan
    values          = { result = "invented-password", bcrypt_hash = "invented-hash" }
  }
  override_resource {
    target          = tls_private_key.registry
    override_during = plan
    values          = { private_key_pem = "leaf\n" }
  }
  override_resource {
    target          = tls_cert_request.registry
    override_during = plan
    values          = { cert_request_pem = "invented-request\n" }
  }
  override_resource {
    target          = tls_locally_signed_cert.registry
    override_during = plan
    values          = { cert_pem = "invented-serving-cert\n" }
  }

  variables {
    cluster_endpoint = "https://api.example.com:6443"
    registry_enabled = true
    registry_image   = "registry.example.com/zot:v1.2.3"
    registry_ca_cert = "invented-ca-cert\n"
    registry_ca_key  = "invented-ca-key\n"
    registry_mirrors = {
      "*"       = ["http://cache.test:5000/v2/windsor"]
      "ghcr.io" = ["http://ghcr.test:5000"]
    }
    controlplanes = [
      { hostname = "cp1", node = "10.0.0.10", endpoint = "203.0.113.10:50000" },
      { hostname = "cp2", node = "10.0.0.11" },
      { hostname = "cp3", node = "10.0.0.12" },
    ]
    workers = [
      { hostname = "w1", node = "10.0.0.20" },
      { hostname = "w2", node = "10.0.0.21", config_patches = "machine: {}\n" },
    ]
  }

  assert {
    condition     = toset(tls_cert_request.registry[0].ip_addresses) == toset(["127.0.0.1", "10.0.0.10", "203.0.113.10"]) && toset(tls_cert_request.registry[1].ip_addresses) == toset(["127.0.0.1", "10.0.0.11"])
    error_message = "Each certificate should name loopback and its own node's addresses"
  }
  assert {
    condition     = length(tls_cert_request.registry[0].dns_names) == 0
    error_message = "No certificate should name the cluster endpoint host"
  }
  assert {
    condition = { for f in yamldecode(local.controlplane_config_patches[0][0]).machine.files : f.path => f.content if !endswith(f.path, ".json") } == {
      "/var/lib/windsor/registry/config/htpasswd" = "windsor:${random_password.registry[0].bcrypt_hash}\n"
      "/var/lib/windsor/registry/config/tls.crt"  = "invented-serving-cert\ninvented-ca-cert\n"
      "/var/lib/windsor/registry/config/tls.key"  = tls_private_key.registry[0].private_key_pem
    }
    error_message = "A control plane should get the password hash, the certificate chain, and the serving key"
  }
  assert {
    condition     = alltrue([for f in yamldecode(local.controlplane_config_patches[0][0]).machine.files : f.permissions == 384])
    error_message = "Only root should read the registry files"
  }
  assert {
    condition     = !anytrue([for p in flatten([local.controlplane_config_patches, local.worker_config_patches]) : strcontains(p, "invented-password") || strcontains(p, "invented-ca-key")])
    error_message = "The password and the CA key must not reach a node"
  }
  assert {
    condition = jsondecode(local.registry_zot_config).http.accessControl.repositories == {
      "**" = { anonymousPolicy = ["read"], policies = [{ users = ["windsor"], actions = ["read", "create", "update", "delete"] }] }
    }
    error_message = "A client without a login should only read"
  }
  assert {
    condition     = yamldecode(local.controlplane_config_patches[0][0]).machine.pods[0].spec.hostNetwork && yamldecode(local.controlplane_config_patches[0][0]).machine.pods[0].spec.containers[0].image == var.registry_image
    error_message = "A control plane should run the registry image on the host network"
  }
  assert {
    condition     = [for p in slice(local.controlplane_config_patches[0], 1, 6) : yamldecode(p).name] == ["10.0.0.10:5000", "10.0.0.11:5000", "10.0.0.12:5000", "127.0.0.1:5000", "203.0.113.10:5000"]
    error_message = "A control plane should trust each registry and its own at loopback"
  }
  assert {
    condition     = [for p in slice(local.worker_config_patches[0], 0, 4) : yamldecode(p)] == [for h in ["10.0.0.10", "203.0.113.10", "10.0.0.11", "10.0.0.12"] : { apiVersion = "v1alpha1", kind = "RegistryTLSConfig", name = "${h}:5000", ca = "invented-ca-cert\n" }]
    error_message = "A worker should trust each control plane's registry and run none"
  }
  assert {
    condition     = local.controlplane_config_patches[1][0] == local.registry_machine_patches[1] && length(local.controlplane_config_patches[1]) == 8
    error_message = "A control plane with a pre-rendered configuration should still get the registry"
  }
  assert {
    condition     = length(local.worker_config_patches[1]) == 7 && local.worker_config_patches[1][6] == var.workers[1].config_patches
    error_message = "A worker with a pre-rendered configuration should trust the registries and keep its own patches last"
  }
  assert {
    condition = [for p in slice(local.controlplane_config_patches[1], 6, 8) : yamldecode(p)] == [
      { apiVersion = "v1alpha1", kind = "RegistryMirrorConfig", name = "*", skipFallback = true, endpoints = [
        { url = "https://127.0.0.1:5000" }, { url = "https://10.0.0.10:5000" }, { url = "https://10.0.0.12:5000" },
        { url = "http://cache.test:5000/v2/windsor", overridePath = true },
      ] },
      { apiVersion = "v1alpha1", kind = "RegistryMirrorConfig", name = "ghcr.io", skipFallback = true, endpoints = [
        { url = "https://127.0.0.1:5000" }, { url = "https://10.0.0.10:5000" }, { url = "https://10.0.0.12:5000" },
        { url = "http://ghcr.test:5000" },
      ] },
    ]
    error_message = "A control plane should ask its own registry, then the other control planes, then the endpoints in registry_mirrors"
  }
  assert {
    condition = [for p in slice(local.worker_config_patches[0], 4, 6) : yamldecode(p).endpoints[*].url] == [
      ["https://10.0.0.10:5000", "https://10.0.0.11:5000", "https://10.0.0.12:5000", "http://cache.test:5000/v2/windsor"],
      ["https://10.0.0.10:5000", "https://10.0.0.11:5000", "https://10.0.0.12:5000", "http://ghcr.test:5000"],
    ]
    error_message = "A worker should ask the control planes in order, then the endpoints in registry_mirrors"
  }
  assert {
    condition     = output.registry_password == random_password.registry[0].result
    error_message = "registry_password should be the generated password"
  }
}

# Verifies that the registry keeps its data on the windsor-registry volume
run "registry_data_volume" {
  command = plan

  override_resource {
    target          = random_password.registry
    override_during = plan
    values          = { bcrypt_hash = "invented-hash", result = "invented-password" }
  }

  override_resource {
    target          = tls_private_key.registry
    override_during = plan
    values          = { private_key_pem = "leaf\n" }
  }
  override_resource {
    target          = tls_cert_request.registry
    override_during = plan
    values          = { cert_request_pem = "invented-request\n" }
  }
  override_resource {
    target          = tls_locally_signed_cert.registry
    override_during = plan
    values          = { cert_pem = "invented-serving-cert\n" }
  }

  variables {
    registry_enabled     = true
    registry_image       = "registry.example.com/zot:v1.2.3"
    registry_data_volume = true
    registry_ca_cert     = "invented-ca-cert\n"
    registry_ca_key      = "invented-ca-key\n"
    controlplanes        = [{ node = "10.0.0.10" }]
    workers              = [{ node = "10.0.0.20" }]
  }

  assert {
    condition     = yamldecode(local.registry_machine_patches[0]).machine.pods[0].spec.volumes[1].hostPath == { path = "/var/mnt/windsor-registry", type = "Directory" }
    error_message = "The registry should need its data volume"
  }
  assert {
    condition = [
      for p in [local.controlplane_config_patches[0], local.worker_config_patches[0]] : [for d in p : yamldecode(d) if strcontains(d, "RegistryMirrorConfig")]
      ] == [for url in ["https://127.0.0.1:5000", "https://10.0.0.10:5000"] : [
        { apiVersion = "v1alpha1", kind = "RegistryMirrorConfig", name = "*", skipFallback = true, endpoints = [{ url = url }] }
    ]]
    error_message = "Without registry_mirrors, each node should pull every image from the control plane"
  }
}

# Installs a cluster without the data volume. The next run changes registry_data_volume in the same state.
run "installed_without_registry" {
  command   = apply
  state_key = "installed_without_registry"

  plan_options {
    target = [terraform_data.endpoint_check]
  }
  variables {
    controlplanes = [{ node = "10.0.0.10" }]
  }
}

# Verifies that an installed cluster rejects the data volume
run "installed_cluster_rejects_registry_data_volume" {
  command   = plan
  state_key = "installed_without_registry"

  plan_options {
    target = [terraform_data.endpoint_check]
  }
  variables {
    registry_enabled     = true
    registry_image       = "registry.example.com/zot:v1.2.3"
    registry_data_volume = true
    registry_ca_cert     = "invented-ca-cert"
    registry_ca_key      = "invented-ca-key"
    controlplanes        = [{ node = "10.0.0.10" }]
  }

  expect_failures = [terraform_data.endpoint_check]
}

# Installs a cluster with the data volume, then turns the registry off and on in the same state
run "installed_with_registry" {
  command   = apply
  state_key = "installed_with_registry"

  plan_options {
    target = [terraform_data.endpoint_check]
  }
  variables {
    registry_enabled     = true
    registry_image       = "registry.example.com/zot:v1.2.3"
    registry_data_volume = true
    registry_ca_cert     = "invented-ca-cert"
    registry_ca_key      = "invented-ca-key"
    controlplanes        = [{ node = "10.0.0.10" }]
  }
}

run "registry_turned_off" {
  command   = apply
  state_key = "installed_with_registry"

  plan_options {
    target = [terraform_data.endpoint_check]
  }
  variables {
    controlplanes = [{ node = "10.0.0.10" }]
  }
}

run "registry_turned_on_again" {
  command   = plan
  state_key = "installed_with_registry"

  plan_options {
    target = [terraform_data.endpoint_check]
  }
  variables {
    registry_enabled     = true
    registry_image       = "registry.example.com/zot:v1.2.3"
    registry_data_volume = true
    registry_ca_cert     = "invented-ca-cert"
    registry_ca_key      = "invented-ca-key"
    controlplanes        = [{ node = "10.0.0.10" }]
  }

  assert {
    condition     = terraform_data.endpoint_check.triggers_replace == true
    error_message = "A cluster installed with the data volume should accept it again"
  }
}

# Verifies that the registry is rejected when another module delivers the machine configuration
run "registry_rejects_skipped_config_apply" {
  command = plan

  variables {
    upgrade_nodes             = false
    registry_enabled          = true
    registry_image            = "registry.example.com/zot:v1.2.3"
    skip_machine_config_apply = true
    controlplanes             = [{ node = "10.0.0.10" }]
  }

  expect_failures = [random_password.registry]
}

# Verifies that the registry is rejected without an image
run "registry_requires_image" {
  command = plan

  variables {
    registry_enabled = true
    controlplanes    = [{ node = "10.0.0.10" }]
  }

  expect_failures = [var.registry_image]
}
