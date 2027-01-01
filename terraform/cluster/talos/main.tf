// Define the required Terraform version and providers
terraform {
  required_version = ">= 1.12.2"
  required_providers {
    talos = {
      source  = "siderolabs/talos"
      version = "0.11.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "2.9.1"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "4.4.2"
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Machine Secrets
#-----------------------------------------------------------------------------------------------------------------------
# Cluster identity (CA, etcd CA, k8s CA, bootstrap token, encryption secret).
# Generated locally when no upstream secrets are supplied — the default for
# incus/metal/docker/aws/azure paths. On the hyperv CIDATA path, compute/hyperv
# generates and exports them; they flow back here via
# var.machine_secrets / var.client_configuration and the count-gated resource
# below stays at zero. local.machine_secrets / local.client_configuration pick
# whichever source is active.
#
# Full teardown (including compute) is required before re-apply: regenerating
# secrets mints a new CA, and leftover Docker volumes holding the old CA break
# the TLS handshake otherwise.
resource "talos_machine_secrets" "this" {
  count = var.machine_secrets == null ? 1 : 0

  talos_version = "v${var.talos_version}"

  lifecycle {
    # Workaround for siderolabs/terraform-provider-talos#352 — remove once fixed.
    ignore_changes = [talos_version]
  }
}

# State address migration: this resource used to be unconditional (no count
# gate) before var.machine_secrets / var.client_configuration were added.
# Introducing the count gate changes the address from `.this` to `.this[0]`;
# without a moved block, Terraform destroys and recreates, minting a fresh CA
# and breaking TLS with already-running nodes that still trust the old CA.
moved {
  from = talos_machine_secrets.this
  to   = talos_machine_secrets.this[0]
}

# Endpoint precondition. terraform_data is the standard "vehicle for preconditions"
# pattern used elsewhere in this repo (e.g. compute/incus). Hosted on a separate
# resource rather than the talos_machine_secrets lifecycle so it still fires when
# the secrets resource is count-gated off (hyperv path with upstream secrets).
# triggers_replace keeps the registry_data_volume of the first apply, when Talos made the volumes.
resource "terraform_data" "endpoint_check" {
  lifecycle {
    precondition {
      condition     = local.cluster_endpoint != "" && can(regex("^https://", local.cluster_endpoint))
      error_message = "cluster_endpoint could not be derived: set cluster.endpoint or ensure compute is applied so controlplanes have endpoints."
    }
    precondition {
      condition     = var.vip_interface == null || local.vip != ""
      error_message = "vip_interface needs a cluster_endpoint host that is an IPv4 address no control plane uses."
    }
    ignore_changes = [triggers_replace]
    postcondition {
      condition     = !var.registry_data_volume || self.triggers_replace == true
      error_message = "cluster.registry.enabled needs a new install of the nodes, because Talos makes the registry volume only when it installs a node. Unset cluster.registry.enabled, or destroy the cluster and install it again."
    }
  }
  input            = local.cluster_endpoint
  triggers_replace = var.registry_data_volume
}

#-----------------------------------------------------------------------------------------------------------------------
# Locals
#-----------------------------------------------------------------------------------------------------------------------

locals {
  # machine_secrets / client_configuration come from EITHER an upstream
  # compute module (when var.machine_secrets is set) OR the locally-generated
  # talos_machine_secrets resource (default). Every downstream reference uses
  # these locals — never the resource attributes directly.
  machine_secrets      = var.machine_secrets != null ? var.machine_secrets : talos_machine_secrets.this[0].machine_secrets
  client_configuration = var.client_configuration != null ? var.client_configuration : talos_machine_secrets.this[0].client_configuration

  talosconfig      = data.talos_client_configuration.this.talos_config
  talosconfig_path = "${var.context_path}/.talos/config"
  kubeconfig_path  = "${var.context_path}/.kube/config"

  controlplanes = [for cp in var.controlplanes : merge(cp, { endpoint = coalesce(cp.endpoint, cp.node) })]
  workers       = [for w in var.workers : merge(w, { endpoint = coalesce(w.endpoint, w.node) })]

  cluster_endpoint = var.cluster_endpoint != "" ? var.cluster_endpoint : (length(local.controlplanes) > 0 ? "https://${split(":", local.controlplanes[0].endpoint)[0]}:6443" : "")

  # Shared control-plane VIP: the cluster_endpoint host when vip_interface is set and no control plane uses it.
  cluster_endpoint_host = try(regex("^https://([^:/]+)", local.cluster_endpoint)[0], "")
  controlplane_hosts    = flatten([for cp in local.controlplanes : [cp.node, regex("^(?:[a-z]+://)?([^:/]+)", cp.endpoint)[0]]])
  vip                   = var.vip_interface != null && can(cidrhost("${local.cluster_endpoint_host}/32", 0)) && !contains(local.controlplane_hosts, local.cluster_endpoint_host) ? local.cluster_endpoint_host : ""
  vip_patch             = local.vip != "" ? yamlencode({ machine = { network = { interfaces = [merge(var.vip_interface, { vip = { ip = local.vip } })] } } }) : ""


  # Callers that deliver the machineconfig out of band (hyperv CIDATA) skip the
  # apply, which would otherwise wipe the per-node static IP back to DHCP.
  skip_machine_config_apply = var.skip_machine_config_apply != null ? var.skip_machine_config_apply : var.machine_secrets != null

  # extraMounts from raw volume strings (path or host:dest; path = part after ":" if present).
  # yamlencode() produces quoted keys (Terraform/Go); common_config_patches from blueprint is unquoted YAML. Both valid.
  controlplane_extra_mounts       = [for v in var.controlplane_volumes : { source = length(split(":", v)) > 1 ? split(":", v)[1] : v, destination = length(split(":", v)) > 1 ? split(":", v)[1] : v, type = "bind", options = ["rbind", "rw"] }]
  worker_extra_mounts             = [for v in var.worker_volumes : { source = length(split(":", v)) > 1 ? split(":", v)[1] : v, destination = length(split(":", v)) > 1 ? split(":", v)[1] : v, type = "bind", options = ["rbind", "rw"] }]
  controlplane_extra_mounts_patch = length(var.controlplane_volumes) > 0 ? yamlencode({ machine = { kubelet = { extraMounts = local.controlplane_extra_mounts } } }) : ""
  worker_extra_mounts_patch       = length(var.worker_volumes) > 0 ? yamlencode({ machine = { kubelet = { extraMounts = local.worker_extra_mounts } } }) : ""

  # Per-node UserVolumeConfig docs from node.disks; nodes without disks get none.
  # Three cases, all resolved at plan time — no post-boot discovery needed:
  #   device set   → raw block volume (volumeType: disk), pinned to dev_path
  #   selector set → filesystem volume (xfs), CEL expression provided by caller (e.g. metal per-node serial)
  #   size only    → filesystem volume (xfs), size-based CEL (safe for provisioned platforms like Incus
  #                  where we created exactly one disk of that size)
  # Filesystem volumes are partitions, which Talos rejects without a size; maxSize = 100% fills the disk.
  controlplane_block_docs = [for cp in var.controlplanes : [for i, d in cp.disks :
    (d.device != null && d.device != "") ? yamlencode({
      apiVersion = "v1alpha1", kind = "UserVolumeConfig", name = coalesce(d.name, "disk-${i}"),
      volumeType = "disk", provisioning = { diskSelector = { match = "disk.dev_path == '${d.device}'" } }
      }) : yamlencode({
      apiVersion   = "v1alpha1", kind = "UserVolumeConfig", name = coalesce(d.name, "disk-${i}"),
      provisioning = { diskSelector = { match = (d.selector != null && d.selector != "") ? d.selector : "!system_disk && disk.size == ${d.size}u * GB" }, maxSize = "100%" },
      filesystem   = { type = "xfs", projectQuotaSupport = var.volume_quota }
    })
    if d.size != null || (d.device != null && d.device != "") || (d.selector != null && d.selector != "")
  ]]
  worker_block_docs = [for w in var.workers : [for i, d in w.disks :
    (d.device != null && d.device != "") ? yamlencode({
      apiVersion = "v1alpha1", kind = "UserVolumeConfig", name = coalesce(d.name, "disk-${i}"),
      volumeType = "disk", provisioning = { diskSelector = { match = "disk.dev_path == '${d.device}'" } }
      }) : yamlencode({
      apiVersion   = "v1alpha1", kind = "UserVolumeConfig", name = coalesce(d.name, "disk-${i}"),
      provisioning = { diskSelector = { match = (d.selector != null && d.selector != "") ? d.selector : "!system_disk && disk.size == ${d.size}u * GB" }, maxSize = "100%" },
      filesystem   = { type = "xfs", projectQuotaSupport = var.volume_quota }
    })
    if d.size != null || (d.device != null && d.device != "") || (d.selector != null && d.selector != "")
  ]]

  # Each node's config patches, in apply order: the common patches, the module's own patches, then the caller's role
  # and node patches, which win wherever they set the same key.
  controlplane_config_patches = [for i, cp in var.controlplanes : [for p in compact(concat(
    [var.common_config_patches, local.vip_patch, local.controlplane_extra_mounts_patch],
    local.controlplane_block_docs[i],
    local.controlplane_registry_patches[i],
    [var.controlplane_config_patches, cp.config_patches],
  )) : p if p != "null"]]
  worker_config_patches = [for i, w in var.workers : [for p in compact(concat(
    [var.common_config_patches, local.worker_extra_mounts_patch],
    local.worker_block_docs[i],
    local.worker_registry_patches,
    [var.worker_config_patches, w.config_patches],
  )) : p if p != "null"]]

  # A node whose hostname has an entry in var.machine_configurations applies it with only the registry patches and its
  # own config_patches.
  prerendered_hosts        = nonsensitive(toset(keys(var.machine_configurations)))
  controlplane_prerendered = [for cp in var.controlplanes : cp.hostname != null && contains(local.prerendered_hosts, cp.hostname)]
  worker_prerendered       = [for w in var.workers : w.hostname != null && contains(local.prerendered_hosts, w.hostname)]
  controlplane_apply_patches = [for i, cp in var.controlplanes :
    local.controlplane_prerendered[i] ? compact(concat(local.controlplane_registry_patches[i], [cp.config_patches])) : local.controlplane_config_patches[i]
  ]
  worker_apply_patches = [for i, w in var.workers :
    local.worker_prerendered[i] ? compact(concat(local.worker_registry_patches, [w.config_patches])) : local.worker_config_patches[i]
  ]
}

#-----------------------------------------------------------------------------------------------------------------------
# Node Registry
#-----------------------------------------------------------------------------------------------------------------------
# A Zot registry on port 5000 of each control plane, as a static pod. A pull needs no login, and a push needs the password.

locals {
  registry_config_dir    = "/var/lib/windsor/registry/config"
  registry_controlplanes = var.registry_enabled ? var.controlplanes : []

  registry_data_dir = var.registry_data_volume ? "/var/mnt/windsor-registry" : "/var/lib/windsor/registry/data"

  # A 10 GB volume for the registry data, which EPHEMERAL leaves free.
  registry_volume_docs = var.registry_data_volume ? [
    yamlencode({ apiVersion = "v1alpha1", kind = "VolumeConfig", name = "EPHEMERAL", provisioning = { maxSize = "-10GB", grow = true } }),
    yamlencode({ apiVersion = "v1alpha1", kind = "UserVolumeConfig", name = "windsor-registry", provisioning = { diskSelector = { match = "system_disk" }, minSize = "9GB", maxSize = "10GB" } }),
  ] : []

  # Certificate names of each control plane: loopback and the node's own addresses.
  registry_hosts = [for i, cp in local.registry_controlplanes : distinct(compact([
    "127.0.0.1", cp.node, regex("^(?:[a-z]+://)?([^:/]+)", local.controlplanes[i].endpoint)[0],
  ]))]

  registry_zot_config = jsonencode({
    distSpecVersion = "1.1.1"
    storage = {
      rootDirectory = "/var/lib/registry"
      gc            = true
      retention     = { policies = [{ repositories = ["**"], deleteReferrers = false, deleteUntagged = false }] }
    }
    http = {
      address = "0.0.0.0"
      port    = "5000"
      compat  = ["docker2s2"]
      tls     = { cert = "/etc/zot/tls.crt", key = "/etc/zot/tls.key" }
      auth    = { htpasswd = { path = "/etc/zot/htpasswd" }, failDelay = 5 }
      accessControl = {
        repositories = {
          "**" = {
            anonymousPolicy = ["read"]
            policies        = [{ users = ["windsor"], actions = ["read", "create", "update", "delete"] }]
          }
        }
      }
    }
    log = { level = "info" }
  })

  registry_pod = {
    apiVersion = "v1"
    kind       = "Pod"
    metadata   = { name = "node-registry", namespace = "kube-system", labels = { "app.kubernetes.io/name" = "node-registry" } }
    spec = {
      hostNetwork       = true
      priority          = 2000001000
      priorityClassName = "system-node-critical"
      securityContext   = { seccompProfile = { type = "RuntimeDefault" } }
      containers = [{
        name           = "zot"
        image          = var.registry_image
        ports          = [{ name = "https", containerPort = 5000, hostPort = 5000 }]
        livenessProbe  = { httpGet = { path = "/livez", port = 5000, scheme = "HTTPS" }, initialDelaySeconds = 10 }
        readinessProbe = { httpGet = { path = "/readyz", port = 5000, scheme = "HTTPS" } }
        resources      = { requests = { cpu = "10m", memory = "64Mi" } }
        securityContext = {
          allowPrivilegeEscalation = false
          capabilities             = { drop = ["ALL"] }
          readOnlyRootFilesystem   = true
        }
        volumeMounts = [
          { name = "config", mountPath = "/etc/zot", readOnly = true },
          { name = "data", mountPath = "/var/lib/registry" },
        ]
      }]
      # A hostPath type fails, because the kubelet container does not mount /var/lib/windsor.
      volumes = [
        { name = "config", hostPath = { path = local.registry_config_dir } },
        # type Directory keeps the pod from starting when the data volume is absent.
        { name = "data", hostPath = merge({ path = local.registry_data_dir }, var.registry_data_volume ? { type = "Directory" } : {}) },
      ]
    }
  }

  registry_machine_patches = [for i, cp in local.registry_controlplanes : yamlencode({
    machine = {
      files = [for name, content in {
        "config.json" = local.registry_zot_config
        "htpasswd"    = "windsor:${random_password.registry[0].bcrypt_hash}\n"
        "tls.crt"     = "${trimspace(tls_locally_signed_cert.registry[i].cert_pem)}\n${trimspace(var.registry_ca_cert)}\n"
        "tls.key"     = tls_private_key.registry[i].private_key_pem
      } : { op = "create", path = "${local.registry_config_dir}/${name}", permissions = 384, content = content }]
      pods = [local.registry_pod]
    }
  })]

  # RegistryTLSConfig documents: every node trusts the registry of each control plane, and a control plane also at loopback.
  registry_trust_hosts = var.registry_enabled ? distinct(local.controlplane_hosts) : []
  registry_trust_docs = { for h in distinct(concat(["127.0.0.1"], local.registry_trust_hosts)) : h => yamlencode({
    apiVersion = "v1alpha1", kind = "RegistryTLSConfig", name = "${h}:5000", ca = var.registry_ca_cert
  }) }

  # The registries each node asks, in order: a control plane its own at loopback and then the others, a worker each control plane.
  registry_urls              = [for cp in local.registry_controlplanes : "https://${cp.node}:5000"]
  registry_controlplane_urls = [for i, url in local.registry_urls : concat(["https://127.0.0.1:5000"], [for j, u in local.registry_urls : u if j != i])]

  # RegistryMirrorConfig documents per node: "*" for every registry, and one for each other name in var.registry_mirrors.
  registry_mirrors = var.registry_enabled ? merge({ "*" = [] }, var.registry_mirrors) : {}
  registry_mirror_docs = [for urls in concat(local.registry_controlplane_urls, [local.registry_urls]) : [
    for name, extra in local.registry_mirrors : yamlencode({
      apiVersion = "v1alpha1", kind = "RegistryMirrorConfig", name = name, skipFallback = true
      endpoints  = [for url in concat(urls, extra) : merge({ url = url }, can(regex("^https?://[^/]+/.", url)) ? { overridePath = true } : {})]
    })
  ]]

  controlplane_registry_patches = [for i, cp in var.controlplanes :
    var.registry_enabled ? concat([local.registry_machine_patches[i]], values(local.registry_trust_docs), local.registry_mirror_docs[i], local.registry_volume_docs) : []
  ]
  worker_registry_patches = concat([for h in local.registry_trust_hosts : local.registry_trust_docs[h]], var.registry_enabled ? local.registry_mirror_docs[length(var.controlplanes)] : [])
}

# The random_password is the push password of the windsor user. Only its bcrypt hash reaches the nodes.
resource "random_password" "registry" {
  count   = var.registry_enabled ? 1 : 0
  length  = 32
  special = false

  lifecycle {
    precondition {
      condition     = !local.skip_machine_config_apply
      error_message = "registry_enabled needs this module to apply the machine configuration, so skip_machine_config_apply must be false."
    }
  }
}

# The tls_private_key is the serving key of each control plane's registry.
resource "tls_private_key" "registry" {
  count       = length(local.registry_controlplanes)
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

# The tls_cert_request names the addresses that clients use for each control plane's registry.
resource "tls_cert_request" "registry" {
  count           = length(local.registry_controlplanes)
  private_key_pem = tls_private_key.registry[count.index].private_key_pem
  ip_addresses    = [for h in local.registry_hosts[count.index] : h if can(cidrhost("${h}/32", 0))]
  dns_names       = [for h in local.registry_hosts[count.index] : h if !can(cidrhost("${h}/32", 0))]

  subject {
    common_name = "node-registry"
  }
}

# The tls_locally_signed_cert is the serving certificate, signed by var.registry_ca_key.
# It renews in the last of its ten years, which restarts the node.
resource "tls_locally_signed_cert" "registry" {
  count                 = length(local.registry_controlplanes)
  cert_request_pem      = tls_cert_request.registry[count.index].cert_request_pem
  ca_private_key_pem    = var.registry_ca_key
  ca_cert_pem           = var.registry_ca_cert
  validity_period_hours = 87600
  early_renewal_hours   = 8760
  allowed_uses          = ["digital_signature", "server_auth"]
}

#-----------------------------------------------------------------------------------------------------------------------
# Image Factory Overlays
#-----------------------------------------------------------------------------------------------------------------------
# One schematic per distinct board overlay, such as rpi_5 for a Raspberry Pi 5. A node with an overlay installs
# from that schematic's metal installer unless it sets install_image.

locals {
  overlays = { for o in [for n in concat(var.controlplanes, var.workers) : n.overlay if n.overlay != null] : o.name => o... }
}

resource "talos_image_factory_schematic" "overlay" {
  for_each = local.overlays

  schematic = yamlencode({
    overlay = {
      name  = each.value[0].name
      image = each.value[0].image
    }
  })
}

locals {
  controlplane_install_images = [for n in var.controlplanes :
    n.install_image != null ? n.install_image :
    n.overlay != null ? "factory.talos.dev/metal-installer/${talos_image_factory_schematic.overlay[n.overlay.name].id}:v${var.talos_version}" :
    "factory.talos.dev/${local.platform_installers[coalesce(n.platform, var.platform)]}/${local.schematic_id}:v${var.talos_version}"
  ]
  worker_install_images = [for n in var.workers :
    n.install_image != null ? n.install_image :
    n.overlay != null ? "factory.talos.dev/metal-installer/${talos_image_factory_schematic.overlay[n.overlay.name].id}:v${var.talos_version}" :
    "factory.talos.dev/${local.platform_installers[coalesce(n.platform, var.platform)]}/${local.schematic_id}:v${var.talos_version}"
  ]
}

#-----------------------------------------------------------------------------------------------------------------------
# Control Planes
#-----------------------------------------------------------------------------------------------------------------------

module "controlplane_bootstrap" {
  source                    = "./modules/machine"
  node                      = var.controlplanes[0].node
  client_configuration      = local.client_configuration
  machine_secrets           = local.machine_secrets
  disk_selector             = lookup(var.controlplanes[0], "disk_selector", null)
  wipe_disk                 = lookup(var.controlplanes[0], "wipe_disk", true)
  extra_kernel_args         = lookup(var.controlplanes[0], "extra_kernel_args", [])
  image                     = local.controlplane_install_images[0]
  cluster_name              = var.cluster_name
  cluster_endpoint          = local.cluster_endpoint
  kubernetes_version        = trimprefix(var.kubernetes_version, "v")
  talos_version             = var.talos_version
  machine_type              = "controlplane"
  endpoint                  = local.controlplanes[0].endpoint
  bootstrap                 = true // Bootstrap the first control plane node
  talosconfig_path          = local.talosconfig_path
  kubeconfig_path           = local.kubeconfig_path
  enable_health_check       = true
  skip_machine_config_apply = local.skip_machine_config_apply
  instance_id               = var.controlplanes[0].instance_id
  config_patches            = local.controlplane_apply_patches[0]
  machine_configuration     = local.controlplane_prerendered[0] ? var.machine_configurations[var.controlplanes[0].hostname] : null
}

module "controlplanes" {
  count = max(length(var.controlplanes) - 1, 0) // Don't create more control planes if there are none

  source                    = "./modules/machine"
  node                      = var.controlplanes[count.index + 1].node
  client_configuration      = local.client_configuration
  machine_secrets           = local.machine_secrets
  disk_selector             = lookup(var.controlplanes[count.index + 1], "disk_selector", null)
  wipe_disk                 = lookup(var.controlplanes[count.index + 1], "wipe_disk", true)
  extra_kernel_args         = lookup(var.controlplanes[count.index + 1], "extra_kernel_args", [])
  image                     = local.controlplane_install_images[count.index + 1]
  cluster_name              = var.cluster_name
  cluster_endpoint          = local.cluster_endpoint
  kubernetes_version        = trimprefix(var.kubernetes_version, "v")
  talos_version             = var.talos_version
  machine_type              = "controlplane"
  endpoint                  = local.controlplanes[count.index + 1].endpoint
  bootstrap                 = false // Do not bootstrap other control plane nodes
  talosconfig_path          = local.talosconfig_path
  kubeconfig_path           = local.kubeconfig_path
  enable_health_check       = true
  skip_machine_config_apply = local.skip_machine_config_apply
  instance_id               = var.controlplanes[count.index + 1].instance_id
  apply_after               = module.controlplane_bootstrap.health_check_id
  config_patches            = local.controlplane_apply_patches[count.index + 1]
  machine_configuration     = local.controlplane_prerendered[count.index + 1] ? var.machine_configurations[var.controlplanes[count.index + 1].hostname] : null
}

#-----------------------------------------------------------------------------------------------------------------------
# Workers
#-----------------------------------------------------------------------------------------------------------------------

module "workers" {
  count = length(var.workers)

  source                    = "./modules/machine"
  node                      = var.workers[count.index].node
  client_configuration      = local.client_configuration
  machine_secrets           = local.machine_secrets
  disk_selector             = lookup(var.workers[count.index], "disk_selector", null)
  wipe_disk                 = lookup(var.workers[count.index], "wipe_disk", true)
  extra_kernel_args         = lookup(var.workers[count.index], "extra_kernel_args", [])
  image                     = local.worker_install_images[count.index]
  cluster_name              = var.cluster_name
  cluster_endpoint          = local.cluster_endpoint
  kubernetes_version        = trimprefix(var.kubernetes_version, "v")
  talos_version             = var.talos_version
  machine_type              = "worker"
  endpoint                  = local.workers[count.index].endpoint
  talosconfig_path          = local.talosconfig_path
  kubeconfig_path           = local.kubeconfig_path
  enable_health_check       = true
  skip_machine_config_apply = local.skip_machine_config_apply
  instance_id               = var.workers[count.index].instance_id
  apply_after               = module.controlplane_bootstrap.health_check_id
  config_patches            = local.worker_apply_patches[count.index]
  machine_configuration     = local.worker_prerendered[count.index] ? var.machine_configurations[var.workers[count.index].hostname] : null
}

#-----------------------------------------------------------------------------------------------------------------------
# In-place Talos Upgrade
#-----------------------------------------------------------------------------------------------------------------------
# Upgrades a node to its installer image (install_image, board overlay, else its platform's installer) unless it already
# runs var.talos_version.
# Order: bootstrap control plane, other control planes, workers. The step MUST run with parallelism 1 so nodes in a group upgrade one at a time.

locals {
  schematic_id        = coalesce(var.talos_schematic_id, "376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba")
  platform_installers = { metal = "metal-installer", nocloud = "nocloud-installer" }
  upgrade_flags       = "${var.powercycle_reboot ? " --reboot-mode powercycle" : ""}${var.upgrade_offline_timeout != "" ? " --offline-timeout ${var.upgrade_offline_timeout}" : ""}"
}

resource "terraform_data" "upgrade_bootstrap" {
  count      = var.upgrade_nodes && length(var.controlplanes) > 0 ? 1 : 0
  depends_on = [module.controlplane_bootstrap, module.controlplanes, module.workers]

  triggers_replace = [local.controlplane_install_images[0]]

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${var.controlplanes[0].node} --image ${local.controlplane_install_images[0]} --skip-if-current --timeout ${var.upgrade_timeout}${local.upgrade_flags}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

resource "terraform_data" "upgrade_controlplane" {
  count      = var.upgrade_nodes ? max(length(var.controlplanes) - 1, 0) : 0
  depends_on = [terraform_data.upgrade_bootstrap]

  triggers_replace = [local.controlplane_install_images[count.index + 1]]

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${var.controlplanes[count.index + 1].node} --image ${local.controlplane_install_images[count.index + 1]} --skip-if-current --timeout ${var.upgrade_timeout}${local.upgrade_flags}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

resource "terraform_data" "upgrade_worker" {
  count      = var.upgrade_nodes ? length(var.workers) : 0
  depends_on = [terraform_data.upgrade_bootstrap, terraform_data.upgrade_controlplane]

  triggers_replace = [local.worker_install_images[count.index]]

  provisioner "local-exec" {
    command = "windsor upgrade node --node ${var.workers[count.index].node} --image ${local.worker_install_images[count.index]} --skip-if-current --timeout ${var.upgrade_timeout}${local.upgrade_flags}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# API Server Readiness
#-----------------------------------------------------------------------------------------------------------------------

# Waits for the Kubernetes API after every control plane is configured or upgraded.
resource "terraform_data" "apiserver_ready" {
  count = length(var.controlplanes) > 0 ? 1 : 0
  depends_on = [
    module.workers,
    terraform_data.upgrade_controlplane,
    terraform_data.upgrade_worker,
  ]

  triggers_replace = concat(
    [module.controlplane_bootstrap.health_check_id],
    module.controlplanes[*].health_check_id,
    terraform_data.upgrade_bootstrap[*].id,
    terraform_data.upgrade_controlplane[*].id,
  )

  provisioner "local-exec" {
    command = "windsor check node-health --timeout 5m --k8s-endpoint"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Bootstrap Manifests
#-----------------------------------------------------------------------------------------------------------------------

# Applies the manifests a control plane renders, such as kube-proxy and CoreDNS.
resource "terraform_data" "bootstrap_manifests" {
  count      = length(var.controlplanes) > 0 ? 1 : 0
  depends_on = [terraform_data.apiserver_ready]

  triggers_replace = [trimprefix(var.kubernetes_version, "v"), var.talos_version]

  provisioner "local-exec" {
    command = "windsor upgrade bootstrap-manifests --node ${var.controlplanes[0].node}"
    environment = {
      TALOSCONFIG = local.talosconfig_path
      KUBECONFIG  = local.kubeconfig_path
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Config Files
#-----------------------------------------------------------------------------------------------------------------------

data "talos_client_configuration" "this" {
  cluster_name         = var.cluster_name
  client_configuration = local.client_configuration
  endpoints            = local.controlplanes[*].endpoint
}

// Write Talos config to a local file. Content is updated when controlplane endpoints change (e.g. docker-desktop host-reachable 127.0.0.1).
resource "local_sensitive_file" "talosconfig" {
  count = trim(var.context_path, " ") != "" ? 1 : 0 // Create file only if path is specified and not empty/whitespace

  content         = data.talos_client_configuration.this.talos_config
  filename        = local.talosconfig_path
  file_permission = "0600" // Set file permissions to read/write for owner only
}


