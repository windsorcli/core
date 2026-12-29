#-----------------------------------------------------------------------------------------------------------------------
# Setup
#-----------------------------------------------------------------------------------------------------------------------

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "3.3.2"
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Locals
#-----------------------------------------------------------------------------------------------------------------------

locals {
  talosconfig_path = "${var.context_path}/.talos/config"
  kubeconfig_path  = "${var.context_path}/.kube/config"

  # Installer image per node address, without the empty ones.
  controlplane_images = {
    for i, n in var.controlplanes : n.node => lookup(var.controlplane_images, tostring(i), var.image)
    if lookup(var.controlplane_images, tostring(i), var.image) != ""
  }
  worker_images = {
    for i, n in var.workers : n.node => lookup(var.worker_images, tostring(i), var.image)
    if lookup(var.worker_images, tostring(i), var.image) != ""
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# In-place Upgrade — Controlplanes first, then Workers
#-----------------------------------------------------------------------------------------------------------------------
# Controlplanes and workers are separate resource blocks so depends_on guarantees all
# controlplane upgrades complete before any worker upgrade begins.
# Within each group, parallelism=1 on the terraform step (set in the facet) serializes nodes.
#
# windsor upgrade node handles: send upgrade → wait for reboot → verify healthy.
# Triggers on upgrade_image (the image changed) and node (IP changed).

resource "null_resource" "upgrade_controlplane" {
  for_each = local.controlplane_images

  triggers = {
    upgrade_image = each.value
    node          = each.key
  }

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${each.key} --image ${each.value} --timeout 15m${var.powercycle_reboot ? " --reboot-mode powercycle" : ""}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

resource "null_resource" "upgrade_worker" {
  for_each   = local.worker_images
  depends_on = [null_resource.upgrade_controlplane]

  triggers = {
    upgrade_image = each.value
    node          = each.key
  }

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${each.key} --image ${each.value} --timeout 15m${var.powercycle_reboot ? " --reboot-mode powercycle" : ""}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Bootstrap Manifests
#-----------------------------------------------------------------------------------------------------------------------

# Applies the manifests a control plane renders after the node upgrades.
resource "terraform_data" "bootstrap_manifests" {
  count      = length(var.controlplanes) > 0 ? 1 : 0
  depends_on = [null_resource.upgrade_controlplane, null_resource.upgrade_worker]

  triggers_replace = [var.talos_version]

  provisioner "local-exec" {
    command = "windsor upgrade bootstrap-manifests --node ${var.controlplanes[0].node}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}
