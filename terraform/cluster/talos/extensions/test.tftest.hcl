mock_provider "null" {
  mock_resource "null_resource" {}
}

variables {
  context_path  = "/tmp/test"
  talos_version = "1.14.7"
}

# Verifies that a node without an image does not upgrade
run "empty_image_skips_upgrade" {
  command = plan

  variables {
    controlplanes = [{ node = "10.0.0.10" }]
    workers       = [{ node = "10.0.0.20" }]
  }

  assert {
    condition     = length(null_resource.upgrade_controlplane) == 0 && length(null_resource.upgrade_worker) == 0
    error_message = "Should not upgrade nodes that have no image"
  }
}

# Verifies that each node upgrades to its own image
run "nodes_upgrade_to_their_image" {
  command = plan

  variables {
    image               = "factory.talos.dev/installer/shared123:v1.14.7"
    controlplanes       = [{ node = "10.0.0.10" }]
    controlplane_images = { "0" = "factory.talos.dev/installer/ext123:v1.14.7" }
    workers             = [{ node = "10.0.0.20" }, { node = "10.0.0.21" }, { node = "10.0.0.22" }]
    worker_images       = { "0" = "factory.talos.dev/metal-installer/rpi123:v1.14.7", "1" = "" }
  }

  assert {
    condition     = null_resource.upgrade_controlplane["10.0.0.10"].triggers.upgrade_image == "factory.talos.dev/installer/ext123:v1.14.7"
    error_message = "A control plane should upgrade to its image"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.20"].triggers.upgrade_image == "factory.talos.dev/metal-installer/rpi123:v1.14.7"
    error_message = "A worker should upgrade to its image"
  }
  assert {
    condition     = !contains(keys(null_resource.upgrade_worker), "10.0.0.21")
    error_message = "A worker with an empty image should not upgrade"
  }
  assert {
    condition     = null_resource.upgrade_worker["10.0.0.22"].triggers.upgrade_image == var.image
    error_message = "A worker with no worker_images entry should upgrade to image"
  }
}

# Verifies that the manifest sync follows the Talos version on the first control plane
run "bootstrap_manifests_follow_talos_version" {
  command = plan

  variables {
    controlplanes = [{ node = "10.0.0.10" }]
  }

  assert {
    condition     = terraform_data.bootstrap_manifests[0].triggers_replace[0] == var.talos_version
    error_message = "The manifest sync should re-run when the Talos version changes"
  }
}
