mock_provider "talos" {}

mock_provider "null" {
  mock_resource "null_resource" {}
}

variables {
  context_path  = "/tmp/test"
  talos_version = "1.14.7"
}

# Verifies that no upgrade runs without extensions
run "no_extensions_skips_upgrade" {
  command = plan

  variables {
    controlplanes = [{ node = "10.0.0.10", endpoint = "10.0.0.10:50000" }]
  }

  assert {
    condition     = length(null_resource.upgrade_controlplane) == 0
    error_message = "Should not upgrade nodes when no extensions are requested"
  }
}

# Verifies that nodes upgrade to the extensions installer unless they set install_image
run "install_image_replaces_extensions_installer" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.this[0]
    override_during = plan
    values = {
      id = "ext123"
    }
  }

  variables {
    extensions = ["siderolabs/iscsi-tools"]
    controlplanes = [
      { node = "10.0.0.10", endpoint = "10.0.0.10:50000" },
    ]
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000", install_image = "factory.talos.dev/metal-installer/rpi123:v${var.talos_version}" },
    ]
  }

  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/installer/ext123:v${var.talos_version}"
    error_message = "A node without install_image should upgrade to the extensions installer"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.20"].triggers.upgrade_image == "factory.talos.dev/metal-installer/rpi123:v${var.talos_version}"
    error_message = "A node with install_image should upgrade to that image"
  }
}

# Verifies that a node's overlay joins the extensions in one schematic on the metal installer
run "overlay_joins_extensions_schematic" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.this[0]
    override_during = plan
    values = {
      id = "ext123"
    }
  }

  override_resource {
    target          = talos_image_factory_schematic.overlay["rpi_5"]
    override_during = plan
    values = {
      id = "rpi5ext"
    }
  }

  variables {
    extensions = ["siderolabs/iscsi-tools"]
    controlplanes = [
      { node = "10.0.0.10", endpoint = "10.0.0.10:50000", overlay = { name = "rpi_5", image = "siderolabs/sbc-raspberrypi" } },
    ]
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000" },
    ]
  }

  assert {
    condition     = yamldecode(talos_image_factory_schematic.overlay["rpi_5"].schematic).overlay == { name = "rpi_5", image = "siderolabs/sbc-raspberrypi" }
    error_message = "The overlay schematic should hold the node's overlay"
  }
  assert {
    condition     = yamldecode(talos_image_factory_schematic.overlay["rpi_5"].schematic).customization.systemExtensions.officialExtensions == ["siderolabs/iscsi-tools"]
    error_message = "The overlay schematic should hold the extensions"
  }
  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/metal-installer/rpi5ext:v${var.talos_version}"
    error_message = "A node with an overlay should upgrade to the metal installer of the overlay schematic"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.20"].triggers.upgrade_image == "factory.talos.dev/installer/ext123:v${var.talos_version}"
    error_message = "A node without an overlay should upgrade to the extensions installer"
  }
}

# Verifies that base extensions join the schematic ahead of the requested extensions on the platform's installer
run "base_extensions_and_platform" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.this[0]
    override_during = plan
    values = {
      id = "qga123"
    }
  }

  variables {
    base_extensions = ["siderolabs/qemu-guest-agent"]
    extensions      = ["siderolabs/iscsi-tools", "siderolabs/qemu-guest-agent"]
    platform        = "nocloud"
    controlplanes   = [{ node = "10.0.0.10", endpoint = "10.0.0.10:50000" }]
  }

  assert {
    condition     = yamldecode(talos_image_factory_schematic.this[0].schematic).customization.systemExtensions.officialExtensions == ["siderolabs/qemu-guest-agent", "siderolabs/iscsi-tools"]
    error_message = "The schematic should hold the base extensions, then the requested extensions, without duplicates"
  }
  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/nocloud-installer/qga123:v${var.talos_version}"
    error_message = "A node should upgrade to its platform's installer"
  }
}

# Verifies that base extensions alone do not upgrade nodes
run "base_extensions_alone_skip_upgrade" {
  command = plan

  variables {
    base_extensions = ["siderolabs/qemu-guest-agent"]
    controlplanes   = [{ node = "10.0.0.10", endpoint = "10.0.0.10:50000" }]
  }

  assert {
    condition     = length(null_resource.upgrade_controlplane) == 0
    error_message = "Should not upgrade nodes when only base extensions are set"
  }
}

# Verifies that vmware nodes upgrade to the vmware installer
run "vmware_platform" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.node
    override_during = plan
    values = {
      id = "vmt123"
    }
  }

  variables {
    extensions    = ["siderolabs/iscsi-tools"]
    platform      = "vmware"
    controlplanes = [{ node = "10.0.0.10", endpoint = "10.0.0.10:50000", extensions = ["siderolabs/vmtoolsd-guest-agent"] }]
  }

  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/vmware-installer/vmt123:v${var.talos_version}"
    error_message = "A vmware node should upgrade to the vmware installer"
  }
}

# Verifies that platform rejects values outside the supported set
run "platform_rejects_unknown_value" {
  command = plan

  variables {
    platform = "aws"
  }

  expect_failures = [var.platform]
}

# Verifies that a node's platform replaces var.platform on the extensions schematic
run "node_platform_replaces_platform" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.this[0]
    override_during = plan
    values = {
      id = "ext123"
    }
  }

  variables {
    extensions = ["siderolabs/iscsi-tools"]
    platform   = "nocloud"
    controlplanes = [
      { node = "10.0.0.10", endpoint = "10.0.0.10:50000" },
    ]
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000", platform = "metal" },
    ]
  }

  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/nocloud-installer/ext123:v${var.talos_version}"
    error_message = "A node without platform should upgrade to var.platform's installer"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.20"].triggers.upgrade_image == "factory.talos.dev/installer/ext123:v${var.talos_version}"
    error_message = "A node with platform should upgrade to its own platform's installer"
  }
}

# Verifies that an unknown node platform is rejected
run "node_platform_rejects_unknown_value" {
  command = plan

  variables {
    workers = [
      { node = "10.0.0.20", platform = "aws" },
    ]
  }

  expect_failures = [var.workers]
}

# Verifies that a node's own extensions get their own schematic and the other nodes keep the shared one
run "node_extensions_get_own_schematic" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.this[0]
    override_during = plan
    values = {
      id = "shared"
    }
  }

  override_resource {
    target          = talos_image_factory_schematic.node["|siderolabs/iscsi-tools,siderolabs/nvidia-container-toolkit-production"]
    override_during = plan
    values = {
      id = "gpu"
    }
  }

  override_resource {
    target          = talos_image_factory_schematic.node["rpi_generic|siderolabs/iscsi-tools,siderolabs/util-linux-tools"]
    override_during = plan
    values = {
      id = "pi"
    }
  }

  variables {
    extensions = ["siderolabs/iscsi-tools"]
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000" },
      { node = "10.0.0.21", endpoint = "10.0.0.21:50000", extensions = ["siderolabs/nvidia-container-toolkit-production"] },
      { node = "10.0.0.22", endpoint = "10.0.0.22:50000", extensions = ["siderolabs/util-linux-tools"], overlay = { name = "rpi_generic", image = "siderolabs/sbc-raspberrypi" } },
    ]
  }

  assert {
    condition     = null_resource.upgrade_worker["10.0.0.20"].triggers.upgrade_image == "factory.talos.dev/installer/shared:v${var.talos_version}"
    error_message = "A node without extensions should keep the shared schematic"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.21"].triggers.upgrade_image == "factory.talos.dev/installer/gpu:v${var.talos_version}"
    error_message = "A node with extensions should upgrade to its own schematic"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.22"].triggers.upgrade_image == "factory.talos.dev/metal-installer/pi:v${var.talos_version}"
    error_message = "A node with an overlay and extensions should upgrade to the metal installer of its own schematic"
  }
}

# Verifies that nodes with extensions upgrade when no shared extensions are set
run "node_extensions_alone_upgrade_only_that_node" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.node["|siderolabs/nvidia-container-toolkit-production"]
    override_during = plan
    values = {
      id = "gpu"
    }
  }

  variables {
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000" },
      { node = "10.0.0.21", endpoint = "10.0.0.21:50000", extensions = ["siderolabs/nvidia-container-toolkit-production"] },
    ]
  }

  assert {
    condition     = length(null_resource.upgrade_worker) == 1 && null_resource.upgrade_worker["10.0.0.21"].triggers.upgrade_image == "factory.talos.dev/installer/gpu:v${var.talos_version}"
    error_message = "Only the node with extensions should upgrade"
  }
}

# Verifies that worker_extensions joins each worker's extensions by index
run "worker_extensions_join_by_index" {
  command = plan

  override_resource {
    target          = talos_image_factory_schematic.node["|siderolabs/nvidia-container-toolkit-production"]
    override_during = plan
    values = {
      id = "gpu"
    }
  }

  variables {
    workers = [
      { node = "10.0.0.20", endpoint = "10.0.0.20:50000" },
      { node = "10.0.0.21", platform = "metal" },
    ]
    worker_extensions = [[], ["siderolabs/nvidia-container-toolkit-production"]]
  }

  assert {
    condition     = length(null_resource.upgrade_worker) == 1 && null_resource.upgrade_worker["10.0.0.21"].triggers.upgrade_image == "factory.talos.dev/installer/gpu:v${var.talos_version}"
    error_message = "Only the worker at the matching index should upgrade"
  }
}

# Verifies that the manifest sync follows the Talos version on the first control plane
run "bootstrap_manifests_follow_talos_version" {
  command = plan

  variables {
    controlplanes = [{ node = "10.0.0.10", endpoint = "10.0.0.10:50000" }]
  }

  assert {
    condition     = terraform_data.bootstrap_manifests[0].triggers_replace[0] == var.talos_version
    error_message = "The manifest sync should re-run when the Talos version changes"
  }
}
