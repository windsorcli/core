variable "context_path" {
  type        = string
  description = "The path to the context folder, where kubeconfig and talosconfig are stored"
  default     = ""
}

variable "kubernetes_version" {
  description = "The kubernetes version to deploy, with or without a leading v. The v form is the tag of the Kubernetes images."
  type        = string
  # artifact: type=image name=registry.k8s.io/kube-apiserver
  # artifact: type=image name=registry.k8s.io/kube-controller-manager
  # artifact: type=image name=registry.k8s.io/kube-scheduler
  # artifact: type=image name=ghcr.io/siderolabs/kubelet
  # artifact: type=image name=registry.k8s.io/kube-proxy
  default = "v1.37.4"
  validation {
    condition     = can(regex("^v?1\\.\\d+\\.\\d+$", var.kubernetes_version))
    error_message = "The Kubernetes version should be in semantic version format like '1.30.3' or 'v1.30.3'."
  }
}

variable "talos_version" {
  description = "The talos version to deploy. Must match the node image tag (e.g. 1.12.1 for ghcr.io/siderolabs/talos:v1.12.1)."
  type        = string
  # renovate: datasource=github-releases depName=talos package=siderolabs/talos
  default = "1.14.8"
  validation {
    condition     = can(regex("^\\d+\\.\\d+\\.\\d+$", var.talos_version))
    error_message = "The Talos version should be in semantic version format like '1.7.6'."
  }
}

# Pre-generated cluster identity from an upstream module.
# When BOTH are null (default — incus/metal/docker/aws/azure callers): cluster/talos
# generates secrets locally via talos_machine_secrets and applies per-node configs
# over the maintenance-mode Talos API. When BOTH are supplied (hyperv path): the
# secrets came from compute/hyperv, which also signs and wraps per-node configs
# into CIDATA seed ISOs. cluster/talos then skips
# talos_machine_configuration_apply because the configs are already on the nodes
# via CIDATA, and goes straight to talos_machine_bootstrap + health checks.
variable "machine_secrets" {
  description = "Pre-generated Talos machine_secrets (output of an upstream cluster/talos-secrets module). When null (default), cluster/talos generates its own. Must be supplied together with client_configuration."
  type        = any
  sensitive   = true
  default     = null
}

variable "machine_configurations" {
  description = "Pre-rendered machine configurations by node hostname. A node with an entry applies it plus its own config_patches."
  type        = map(string)
  sensitive   = true
  default     = {}
  validation {
    condition     = alltrue([for h in nonsensitive(keys(var.machine_configurations)) : contains(concat([for n in var.controlplanes : n.hostname], [for n in var.workers : n.hostname]), h)])
    error_message = "Each machine_configurations key must match the hostname of a controlplane or worker."
  }
}

variable "skip_machine_config_apply" {
  description = "Skip talos_machine_configuration_apply because the machineconfig reached the nodes out of band (hyperv CIDATA). Null (default) infers it from machine_secrets being supplied."
  type        = bool
  default     = null
}

variable "client_configuration" {
  description = "Pre-generated Talos client_configuration (output of an upstream cluster/talos-secrets module). When null (default), cluster/talos derives it from the locally-generated talos_machine_secrets. Must be supplied together with machine_secrets."
  type        = any
  sensitive   = true
  default     = null
  validation {
    condition     = (var.machine_secrets == null) == (var.client_configuration == null)
    error_message = "machine_secrets and client_configuration must be supplied together (both null = generate locally; both set = use upstream)."
  }
}

# Literal reference that `windsor mirror` scans to hydrate the Talos image.
variable "talos_node_image" {
  description = "Literal Talos node image reference used to pin the image for mirror hydration."
  type        = string
  # artifact: type=image name=ghcr.io/siderolabs/talos
  default = "ghcr.io/siderolabs/talos:v1.14.7"
}

variable "cluster_name" {
  description = "The name of the cluster."
  type        = string
  default     = "talos"
  validation {
    condition     = length(var.cluster_name) > 0
    error_message = "The cluster name must not be empty."
  }
}

variable "cluster_endpoint" {
  description = "The external controlplane API endpoint (https://host:6443). If empty, derived from first controlplane's endpoint (Talos host:port → https://host:6443)."
  type        = string
  default     = "https://localhost:6443"
  validation {
    condition     = var.cluster_endpoint == "" || can(regex("^https://", var.cluster_endpoint))
    error_message = "cluster_endpoint must be empty or start with 'https://'."
  }
}

variable "vip_interface" {
  description = "Talos machine.network.interfaces entry, without vip, that carries the control-plane VIP. When set, the cluster_endpoint host becomes the shared VIP and MUST be an IPv4 address no control plane uses."
  type        = any
  default     = null
  validation {
    condition     = var.vip_interface == null || can(var.vip_interface.deviceSelector) || can(var.vip_interface.interface)
    error_message = "vip_interface must set deviceSelector or interface."
  }
}

variable "platform" {
  description = "Talos platform of the nodes, which picks the Image Factory installer for a node without install_image or overlay."
  type        = string
  default     = "metal"
  validation {
    condition     = contains(["metal", "nocloud"], var.platform)
    error_message = "platform must be \"metal\" or \"nocloud\"."
  }
}

variable "talos_schematic_id" {
  description = "Image Factory schematic ID of the platform installer. Null uses the stock schematic with no extensions."
  type        = string
  default     = null
}

variable "controlplanes" {
  description = "A list of machine configuration details for control planes. endpoint defaults to node. platform replaces var.platform for the node."
  type = list(object({
    hostname = optional(string)
    endpoint = optional(string)
    node     = string
    disks = optional(list(object({
      name     = optional(string)
      size     = optional(number)
      selector = optional(string)
      device   = optional(string)
    })), [])
    disk_selector = optional(object({
      busPath  = optional(string)
      modalias = optional(string)
      model    = optional(string)
      name     = optional(string)
      serial   = optional(string)
      size     = optional(string)
      type     = optional(string)
      uuid     = optional(string)
      wwid     = optional(string)
    }))
    wipe_disk         = optional(bool, true)
    extra_kernel_args = optional(list(string), [])
    install_image     = optional(string)
    platform          = optional(string)
    overlay = optional(object({
      name  = string
      image = string
    }))
    config_patches = optional(string, "")
    instance_id    = optional(string)
  }))
  default = []

  validation {
    condition     = alltrue([for controlplane in var.controlplanes : alltrue([for doc in split("\n---\n", controlplane.config_patches) : doc == "" || can(yamldecode(doc))])])
    error_message = "Each controlplane's config_patches must be an empty string or valid YAML documents."
  }

  validation {
    condition     = alltrue([for n in var.controlplanes : n.platform == null || contains(["metal", "nocloud"], n.platform)])
    error_message = "Each controlplane's platform must be \"metal\" or \"nocloud\"."
  }
}

variable "workers" {
  description = "A list of machine configuration details. endpoint defaults to node. platform replaces var.platform for the node."
  type = list(object({
    hostname = optional(string)
    endpoint = optional(string)
    node     = string
    disks = optional(list(object({
      name     = optional(string)
      size     = optional(number)
      selector = optional(string)
      device   = optional(string)
    })), [])
    disk_selector = optional(object({
      busPath  = optional(string)
      modalias = optional(string)
      model    = optional(string)
      name     = optional(string)
      serial   = optional(string)
      size     = optional(string)
      type     = optional(string)
      uuid     = optional(string)
      wwid     = optional(string)
    }))
    wipe_disk         = optional(bool, true)
    extra_kernel_args = optional(list(string), [])
    install_image     = optional(string)
    platform          = optional(string)
    overlay = optional(object({
      name  = string
      image = string
    }))
    config_patches = optional(string, "")
    instance_id    = optional(string)
  }))
  default = []

  validation {
    condition     = alltrue([for worker in var.workers : alltrue([for doc in split("\n---\n", worker.config_patches) : doc == "" || can(yamldecode(doc))])])
    error_message = "Each worker's config_patches must be an empty string or valid YAML documents."
  }

  validation {
    condition     = alltrue([for n in var.workers : n.platform == null || contains(["metal", "nocloud"], n.platform)])
    error_message = "Each worker's platform must be \"metal\" or \"nocloud\"."
  }
}

variable "common_config_patches" {
  description = "A YAML string of common config patches to apply. Can be an empty string, valid YAML, or several YAML documents separated by --- lines."
  type        = string
  default     = ""
  sensitive   = true
  validation {
    condition     = alltrue([for doc in split("\n---\n", var.common_config_patches) : doc == "" || can(yamldecode(doc))])
    error_message = "common_config_patches must be an empty string or valid YAML documents."
  }
}

variable "controlplane_config_patches" {
  description = "A YAML string of controlplane config patches, applied after common_config_patches and the module's own patches, so they win wherever both set the same key. Can be an empty string, valid YAML, or several YAML documents separated by --- lines."
  type        = string
  default     = ""
  validation {
    condition     = alltrue([for doc in split("\n---\n", var.controlplane_config_patches) : doc == "" || can(yamldecode(doc))])
    error_message = "controlplane_config_patches must be an empty string or valid YAML documents."
  }
}

variable "worker_config_patches" {
  description = "A YAML string of worker config patches, applied after common_config_patches and the module's own patches, so they win wherever both set the same key. Can be an empty string, valid YAML, or several YAML documents separated by --- lines."
  type        = string
  default     = ""
  validation {
    condition     = alltrue([for doc in split("\n---\n", var.worker_config_patches) : doc == "" || can(yamldecode(doc))])
    error_message = "worker_config_patches must be an empty string or valid YAML documents."
  }
}

variable "worker_volumes" {
  description = "Raw volume strings (path or host:dest). Talos extraMounts use the path (part after ':' if present)."
  type        = list(string)
  default     = []
}

variable "controlplane_volumes" {
  description = "Raw volume strings (path or host:dest). Talos extraMounts use the path (part after ':' if present)."
  type        = list(string)
  default     = []
}

variable "upgrade_nodes" {
  description = "Upgrade each node in place to the installer image for talos_version when its running version differs. Set false when cluster/talos/extensions owns the upgrade."
  type        = bool
  default     = true
}

variable "powercycle_reboot" {
  description = "Use a full ACPI power-cycle reboot instead of kexec during the node upgrade."
  type        = bool
  default     = false
}

variable "upgrade_timeout" {
  description = "Timeout for each node's upgrade, as a Go duration such as 15m or 1h30m. Applies per node, including the reboot wait."
  type        = string
  default     = "15m"
  validation {
    condition     = can(regex("^([0-9]+(ms|s|m|h))+$", var.upgrade_timeout))
    error_message = "upgrade_timeout must be a duration such as 15m or 1h30m."
  }
}

variable "upgrade_offline_timeout" {
  description = "Timeout for a node to confirm it rebooted after the upgrade request, as a Go duration. Empty uses the windsor default."
  type        = string
  default     = ""
  validation {
    condition     = var.upgrade_offline_timeout == "" || can(regex("^([0-9]+(ms|s|m|h))+$", var.upgrade_offline_timeout))
    error_message = "upgrade_offline_timeout must be empty or a duration such as 3m or 10m."
  }
}

variable "volume_quota" {
  description = "Mount the XFS filesystem volumes made from node disks with project quotas."
  type        = bool
  default     = false
}

variable "registry_enabled" {
  description = "Run a registry on port 5000 of each control plane, which every node trusts and pulls its images from. A change takes effect when each control plane restarts."
  type        = bool
  default     = false
}

variable "registry_data_volume" {
  description = "Keep the registry data on the windsor-registry volume, which the control-plane machine config MUST declare. Talos creates it when it installs the node, so the module rejects a change to true after the first apply. Needs registry_enabled and a node that is not a container."
  type        = bool
  default     = false
}

variable "registry_ca_cert" {
  description = "PEM-encoded CA certificate chain that signs the registry certificates. Required with registry_enabled."
  type        = string
  default     = ""
}

variable "registry_ca_key" {
  description = "PEM-encoded private key of registry_ca_cert. Required with registry_enabled."
  type        = string
  default     = ""
  sensitive   = true
}

variable "registry_mirrors" {
  description = "Endpoint URLs that every node asks after the registries on the control planes, by image registry. The * entry covers each image registry without its own entry. Used only with registry_enabled."
  type        = map(list(string))
  default     = {}
}

variable "registry_image" {
  description = "Image of the registry on the control planes."
  type        = string
  # artifact: type=image name=ghcr.io/project-zot/zot-minimal
  default = "ghcr.io/project-zot/zot-minimal:v2.1.24@sha256:a28ce4b659c680e367de58595122805028b6d73b5487fb48c7219b46f6a82430"
}
