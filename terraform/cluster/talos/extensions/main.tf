#-----------------------------------------------------------------------------------------------------------------------
# Setup
#-----------------------------------------------------------------------------------------------------------------------

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    talos = {
      source  = "siderolabs/talos"
      version = "0.11.0"
    }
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
  talosconfig_path     = "${var.context_path}/.talos/config"
  kubeconfig_path      = "${var.context_path}/.kube/config"
  schematic_extensions = distinct(concat(var.base_extensions, var.extensions))
  controlplanes        = [for i, n in var.controlplanes : merge(n, { extensions = distinct(concat(n.extensions, try(var.controlplane_extensions[i], []))) })]
  workers              = [for i, n in var.workers : merge(n, { extensions = distinct(concat(n.extensions, try(var.worker_extensions[i], []))) })]
}

#-----------------------------------------------------------------------------------------------------------------------
# Image Factory Schematic
#-----------------------------------------------------------------------------------------------------------------------
# Resolves the installer image URL for the base and requested extensions via the Talos Image Factory.
# The same schematic ID is stable across re-plans: factory.talos.dev deduplicates by content.

resource "talos_image_factory_schematic" "this" {
  count = length(var.extensions) > 0 ? 1 : 0

  schematic = yamlencode({
    customization = {
      systemExtensions = {
        officialExtensions = local.schematic_extensions
      }
    }
  })
}

# Nodes with a board overlay, such as rpi_5, take one schematic per overlay that holds the overlay and the
# extensions, installed from the metal installer.
locals {
  overlays = { for o in [for n in concat(local.controlplanes, local.workers) : n.overlay if n.overlay != null] : o.name => o... }
}

resource "talos_image_factory_schematic" "overlay" {
  for_each = length(var.extensions) > 0 ? local.overlays : {}

  schematic = yamlencode({
    overlay = {
      name  = each.value[0].name
      image = each.value[0].image
    }
    customization = {
      systemExtensions = {
        officialExtensions = local.schematic_extensions
      }
    }
  })
}

# Nodes with their own extensions take one schematic per overlay and extension set, since the shared schematic
# does not hold them.
locals {
  node_extension_sets = { for n in concat(local.controlplanes, local.workers) : n.node => sort(distinct(concat(local.schematic_extensions, n.extensions))) if length(n.extensions) > 0 }
  node_schematics = { for k, v in {
    for n in concat(local.controlplanes, local.workers) : "${n.overlay != null ? n.overlay.name : ""}|${join(",", local.node_extension_sets[n.node])}" => {
      overlay    = n.overlay
      extensions = local.node_extension_sets[n.node]
    }... if length(n.extensions) > 0
  } : k => v[0] }
}

resource "talos_image_factory_schematic" "node" {
  for_each = local.node_schematics

  schematic = yamlencode(merge(
    each.value.overlay != null ? { overlay = { name = each.value.overlay.name, image = each.value.overlay.image } } : {},
    { customization = { systemExtensions = { officialExtensions = each.value.extensions } } }
  ))
}

locals {
  platform_installers = { metal = "installer", nocloud = "nocloud-installer", vmware = "vmware-installer" }
  upgrade_image       = length(var.extensions) > 0 ? "factory.talos.dev/${local.platform_installers[var.platform]}/${talos_image_factory_schematic.this[0].id}:v${var.talos_version}" : ""

  node_upgrade_images = { for n in concat(local.controlplanes, local.workers) : n.node => (
    n.install_image != null ? n.install_image :
    length(n.extensions) > 0 ? (
      n.overlay != null
      ? "factory.talos.dev/metal-installer/${talos_image_factory_schematic.node["${n.overlay.name}|${join(",", local.node_extension_sets[n.node])}"].id}:v${var.talos_version}"
      : "factory.talos.dev/${local.platform_installers[n.platform != null ? n.platform : var.platform]}/${talos_image_factory_schematic.node["|${join(",", local.node_extension_sets[n.node])}"].id}:v${var.talos_version}"
    ) :
    local.upgrade_image == "" ? "" :
    n.overlay != null ? "factory.talos.dev/metal-installer/${talos_image_factory_schematic.overlay[n.overlay.name].id}:v${var.talos_version}" :
    n.platform != null ? "factory.talos.dev/${local.platform_installers[n.platform]}/${talos_image_factory_schematic.this[0].id}:v${var.talos_version}" :
    local.upgrade_image
  ) }
}

#-----------------------------------------------------------------------------------------------------------------------
# In-place Upgrade — Controlplanes first, then Workers
#-----------------------------------------------------------------------------------------------------------------------
# Controlplanes and workers are separate resource blocks so depends_on guarantees all
# controlplane upgrades complete before any worker upgrade begins.
# Within each group, parallelism=1 on the terraform step (set in the facet) serializes nodes.
#
# windsor upgrade node handles: send upgrade → wait for reboot → verify healthy.
# Triggers on upgrade_image (extensions list, overlay, or talos version changed) and node (IP changed).

resource "null_resource" "upgrade_controlplane" {
  for_each = { for n in local.controlplanes : n.node => n if local.node_upgrade_images[n.node] != "" }

  triggers = {
    upgrade_image = local.node_upgrade_images[each.key]
    node          = each.value.node
  }

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${each.value.node} --image ${local.node_upgrade_images[each.key]} --timeout 15m${var.powercycle_reboot ? " --reboot-mode powercycle" : ""}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

resource "null_resource" "upgrade_worker" {
  for_each   = { for n in local.workers : n.node => n if local.node_upgrade_images[n.node] != "" }
  depends_on = [null_resource.upgrade_controlplane]

  triggers = {
    upgrade_image = local.node_upgrade_images[each.key]
    node          = each.value.node
  }

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${each.value.node} --image ${local.node_upgrade_images[each.key]} --timeout 15m${var.powercycle_reboot ? " --reboot-mode powercycle" : ""}"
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
