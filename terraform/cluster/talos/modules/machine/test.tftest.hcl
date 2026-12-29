mock_provider "talos" {
  mock_resource "talos_machine_configuration" {}
  mock_resource "talos_machine_configuration_apply" {}
  mock_resource "talos_machine_bootstrap" {}
  mock_resource "talos_cluster_kubeconfig" {}
}

mock_provider "null" {
  mock_resource "null_resource" {}
}

mock_provider "local" {
  mock_resource "local_sensitive_file" {}
}

variables {
  machine_type = "controlplane"
  endpoint     = "dummy"
  node         = "dummy"
  client_configuration = {
    ca_certificate     = "dummy"
    client_certificate = "dummy"
    client_key         = "dummy"
  }
  machine_secrets = {
    certs = {
      etcd = {
        cert = "dummy"
        key  = "dummy"
      }
      k8s = {
        cert = "dummy"
        key  = "dummy"
      }
      k8s_aggregator = {
        cert = "dummy"
        key  = "dummy"
      }
      k8s_serviceaccount = {
        key = "dummy"
      }
      os = {
        cert = "dummy"
        key  = "dummy"
      }
    }
    cluster = {
      id     = "dummy"
      secret = "dummy"
    }
    secrets = {
      bootstrap_token             = "dummy"
      secretbox_encryption_secret = "dummy"
    }
    trustdinfo = {
      token = "dummy"
    }
  }
  cluster_name        = "dummy"
  cluster_endpoint    = "https://dummy"
  kubernetes_version  = "dummy"
  talos_version       = "1.10.1"
  talosconfig_path    = "/tmp/dummy-talosconfig"
  kubeconfig_path     = ""
  enable_health_check = false
}

run "machine_config_patch_with_disk" {
  variables {
    disk_selector = {
      busPath  = ""
      modalias = ""
      model    = ""
      name     = "/dev/sda"
      serial   = ""
      size     = "0"
      type     = ""
      uuid     = ""
      wwid     = ""
    }
    wipe_disk         = true
    extra_kernel_args = ["console=tty0"]
    image             = "test-image"
  }
  assert {
    condition     = strcontains(local.machine_config_patch, "\"name\": \"/dev/sda\"")
    error_message = "Should include disk name /dev/sda"
  }
  assert {
    condition     = strcontains(local.machine_config_patch, "\"extraKernelArgs\":\n    - \"console=tty0\"")
    error_message = "Should include extra kernel arg console=tty0"
  }
  assert {
    condition     = strcontains(local.machine_config_patch, "\"image\": \"test-image\"")
    error_message = "Should include image test-image"
  }
}

run "machine_config_patch_without_disk" {
  variables {
    disk_selector = null
  }
  assert {
    condition     = !can(regex("diskSelector", local.machine_config_patch))
    error_message = "Should not include diskSelector block"
  }
}

run "install_image_omitted_when_null" {
  variables {
    disk_selector = {
      busPath  = ""
      modalias = ""
      model    = ""
      name     = "/dev/sda"
      serial   = ""
      size     = "0"
      type     = ""
      uuid     = ""
      wwid     = ""
    }
  }
  assert {
    condition     = !strcontains(local.machine_config_patch, "image")
    error_message = "Should leave the install image out of the patch when image is null"
  }
}

run "install_image_without_disk_selector" {
  variables {
    disk_selector = null
    image         = "factory.talos.dev/metal-installer/abc123:v1.10.1"
  }
  assert {
    condition     = yamldecode(local.machine_config_patch) == { machine = { install = { image = "factory.talos.dev/metal-installer/abc123:v1.10.1" } } }
    error_message = "Should patch only machine.install.image when no disk_selector is provided"
  }
}

run "config_patches_includes_extra" {
  variables {
    disk_selector = null
    config_patches = [
      <<-EOT
      machine:
        network:
          nameservers:
            - 8.8.8.8
      EOT
    ]
  }
  assert {
    condition     = length(local.config_patches) == 1
    error_message = "Should include only the extra patch when no disk_selector is provided"
  }
  assert {
    condition     = strcontains(local.config_patches[0], "- 8.8.8.8")
    error_message = "Should include nameservers in extra patch"
  }
}

run "config_patches_splits_multi_document_patch" {
  variables {
    disk_selector = null
    config_patches = [
      "cluster:\n  etcd: {}\n---\nmachine:\n  files: []"
    ]
  }
  assert {
    condition     = length(local.config_patches) == 2
    error_message = "Should split a multi-document patch into one patch per document"
  }
}

run "config_patches_with_disk_and_extra" {
  variables {
    disk_selector = {
      busPath  = ""
      modalias = ""
      model    = ""
      name     = "/dev/sda"
      serial   = ""
      size     = "0"
      type     = ""
      uuid     = ""
      wwid     = ""
    }
    config_patches = [
      <<-EOT
      machine:
        network:
          nameservers:
            - 8.8.8.8
      EOT
    ]
  }
  assert {
    condition     = length(local.config_patches) == 2
    error_message = "Should include both machine_config_patch (install block) and extra patch"
  }
  assert {
    condition     = strcontains(local.config_patches[0], "diskSelector")
    error_message = "First patch should be the install/diskSelector block"
  }
  assert {
    condition     = strcontains(local.config_patches[1], "- 8.8.8.8")
    error_message = "Second patch should be the extra nameservers patch"
  }
}

run "bootstrap_mode_generates_kubeconfig" {
  variables {
    bootstrap       = true
    kubeconfig_path = "/tmp/test-kubeconfig"
    disk_selector   = null
  }

  assert {
    condition     = length(talos_cluster_kubeconfig.this) == 1
    error_message = "Should create kubeconfig resource when bootstrap is true"
  }

  assert {
    condition     = length(local_sensitive_file.kubeconfig) == 1
    error_message = "Should create kubeconfig file when bootstrap is true and path is provided"
  }

  assert {
    condition     = local_sensitive_file.kubeconfig[0].filename == "/tmp/test-kubeconfig"
    error_message = "Should write kubeconfig to specified path"
  }
}

run "non_bootstrap_mode_no_kubeconfig" {
  variables {
    bootstrap       = false
    kubeconfig_path = "/tmp/test-kubeconfig"
    disk_selector   = null
  }

  assert {
    condition     = length(talos_cluster_kubeconfig.this) == 0
    error_message = "Should not create kubeconfig resource when bootstrap is false"
  }

  assert {
    condition     = length(local_sensitive_file.kubeconfig) == 0
    error_message = "Should not create kubeconfig file when bootstrap is false"
  }
}

run "bootstrap_mode_empty_kubeconfig_path" {
  variables {
    bootstrap       = true
    kubeconfig_path = ""
    disk_selector   = null
  }

  assert {
    condition     = length(talos_cluster_kubeconfig.this) == 1
    error_message = "Should create kubeconfig resource when bootstrap is true"
  }

  assert {
    condition     = length(local_sensitive_file.kubeconfig) == 0
    error_message = "Should not create kubeconfig file when path is empty"
  }
}

run "health_check_command_bootstrap_mode" {
  variables {
    bootstrap     = true
    node          = "192.168.1.10"
    endpoint      = "192.168.1.10:50000"
    disk_selector = null
  }

  assert {
    condition     = strcontains(local.health_check_command, "--k8s-endpoint")
    error_message = "Should include --k8s-endpoint flag during bootstrap"
  }

  assert {
    condition     = strcontains(local.health_check_command, "--skip-services dashboard")
    error_message = "Should include --skip-services dashboard flag to skip dashboard health check"
  }

  assert {
    condition     = strcontains(local.health_check_command, "--nodes 192.168.1.10 ")
    error_message = "Should pass the node address to --nodes"
  }
}

run "health_check_command_non_bootstrap_mode" {
  variables {
    bootstrap     = false
    node          = "192.168.1.20"
    endpoint      = "192.168.1.20:50000"
    disk_selector = null
  }

  assert {
    condition     = !strcontains(local.health_check_command, "--k8s-endpoint")
    error_message = "Should not include --k8s-endpoint flag after bootstrap"
  }

  assert {
    condition     = strcontains(local.health_check_command, "--skip-services dashboard")
    error_message = "Should include --skip-services dashboard flag to skip dashboard health check"
  }

  assert {
    condition     = strcontains(local.health_check_command, "--nodes 192.168.1.20 ")
    error_message = "Should pass the node address to --nodes"
  }
}

# Hyper-V NodePort: the endpoint is a bench-side port forward and the node is the guest address.
run "health_check_command_with_forwarded_endpoint" {
  variables {
    bootstrap     = false
    node          = "10.77.0.167"
    endpoint      = "192.168.3.77:40000"
    disk_selector = null
  }

  assert {
    condition     = strcontains(local.health_check_command, "--nodes 10.77.0.167 ")
    error_message = "Should pass the node address, not the endpoint host, to --nodes"
  }

  assert {
    condition     = !strcontains(local.health_check_command, "192.168.3.77")
    error_message = "Should not pass the endpoint host to the health check"
  }
}

run "health_check_command_with_hostname_as_node" {
  variables {
    bootstrap     = false
    node          = "test-node"
    endpoint      = "192.168.1.30:50000"
    disk_selector = null
  }

  assert {
    condition     = strcontains(local.health_check_command, "--nodes test-node ")
    error_message = "Should pass a hostname node to --nodes unchanged"
  }
}

run "apply_after_orders_config_apply" {
  variables {
    apply_after   = "bootstrap-health-check"
    disk_selector = null
  }

  assert {
    condition     = terraform_data.apply_after.input == "bootstrap-health-check"
    error_message = "Should pass apply_after to the resource the config apply depends on"
  }
}

run "machine_configuration_applies_prerendered_config_with_patches" {
  variables {
    disk_selector         = null
    image                 = "factory.talos.dev/installer/abc:v1.10.1"
    machine_configuration = "machine:\n  kubelet:\n    image: ghcr.io/siderolabs/kubelet:v1.37.3\n"
    config_patches        = ["machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n---\napiVersion: v1alpha1\nkind: UserVolumeConfig\nname: openebs\n"]
  }

  assert {
    condition     = talos_machine_configuration_apply.this[0].machine_configuration_input == var.machine_configuration
    error_message = "Should apply machine_configuration in place of the rendered config"
  }

  assert {
    condition     = length(talos_machine_configuration_apply.this[0].config_patches) == 2 && strcontains(talos_machine_configuration_apply.this[0].config_patches[0], "vm.max_map_count") && strcontains(talos_machine_configuration_apply.this[0].config_patches[1], "UserVolumeConfig")
    error_message = "Should apply each config_patches document on top of machine_configuration, without the install patch"
  }
}

run "machine_configuration_change_changes_apply_input" {
  variables {
    disk_selector         = null
    machine_configuration = "machine:\n  kubelet:\n    image: ghcr.io/siderolabs/kubelet:v1.38.0\n"
  }

  assert {
    condition     = strcontains(talos_machine_configuration_apply.this[0].machine_configuration_input, "kubelet:v1.38.0")
    error_message = "Should apply the changed machine_configuration"
  }

  assert {
    condition     = length(talos_machine_configuration_apply.this[0].config_patches) == 0
    error_message = "Should apply no patches when config_patches is empty"
  }
}

run "machine_configuration_null_applies_rendered_config" {
  variables {
    disk_selector  = null
    config_patches = ["machine:\n  sysctls:\n    vm.max_map_count: \"262144\"\n"]
  }

  assert {
    condition     = talos_machine_configuration_apply.this[0].machine_configuration_input == data.talos_machine_configuration.this.machine_configuration
    error_message = "Should apply the rendered config when machine_configuration is null"
  }

  assert {
    condition     = length(talos_machine_configuration_apply.this[0].config_patches) == 0
    error_message = "Should render config_patches into the config rather than patch the apply"
  }
}

run "machine_configuration_skipped_apply" {
  variables {
    disk_selector             = null
    machine_configuration     = "machine:\n  type: worker\n"
    skip_machine_config_apply = true
  }

  assert {
    condition     = length(talos_machine_configuration_apply.this) == 0
    error_message = "Should skip the apply when skip_machine_config_apply is true"
  }
}
