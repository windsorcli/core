variable "machine_type" {
  description = "The machine type, which must be either 'controlplane' or 'worker'."
  type        = string
  validation {
    condition     = can(regex("^(controlplane|worker)$", var.machine_type))
    error_message = "The machine type must be 'controlplane' or 'worker'."
  }
}

variable "endpoint" {
  description = "The endpoint of the machine."
  type        = string
}

variable "node" {
  description = "The node address of the machine."
  type        = string
}

variable "disk_selector" {
  description = "The disk selector to use for the machine."
  type = object({
    busPath  = string
    modalias = string
    model    = string
    name     = string
    serial   = string
    size     = string
    type     = string
    uuid     = string
    wwid     = string
  })
  default = null
}

variable "image" {
  description = "The Talos installer image. Null leaves the install image to the Talos default."
  type        = string
  default     = null
}

variable "wipe_disk" {
  description = "Indicates whether to wipe the install disk."
  type        = bool
  default     = true
}

variable "extra_kernel_args" {
  description = "Additional kernel arguments to pass to the machine."
  type        = list(string)
  default     = []
}

variable "client_configuration" {
  description = "The Talos client configuration."
  type        = any
  sensitive   = true
}

variable "machine_secrets" {
  description = "The Talos machine secrets."
  type        = any
  sensitive   = true
}

variable "cluster_name" {
  description = "The name of the cluster."
  type        = string
  validation {
    condition     = length(var.cluster_name) > 0
    error_message = "The cluster name must not be empty."
  }
}

variable "cluster_endpoint" {
  description = "The cluster endpoint."
  type        = string
  validation {
    condition     = var.cluster_endpoint == "" || can(regex("^https://", var.cluster_endpoint))
    error_message = "The API endpoint must start with 'https://'."
  }
}

variable "kubernetes_version" {
  description = "The Kubernetes version."
  type        = string
}

variable "talos_version" {
  description = "The Talos version."
  type        = string
}

variable "config_patches" {
  description = "The configuration patches to apply to the machine. Applied on top of machine_configuration when it is set."
  type        = list(string)
  default     = []
}

variable "bootstrap" {
  description = "Indicates whether to bootstrap the machine."
  type        = bool
  default     = false
}

variable "talosconfig_path" {
  description = "Path to the talosconfig file for health checking."
  type        = string
}

variable "enable_health_check" {
  description = "Whether to enable health checking for this node."
  type        = bool
  default     = true
}

variable "kubeconfig_path" {
  description = "Path where the kubeconfig file should be written when bootstrap is true."
  type        = string
  default     = ""
}

variable "machine_configuration" {
  description = "A pre-rendered machine configuration to apply in place of the one rendered from this module's inputs."
  type        = string
  sensitive   = true
  default     = null
}

# Set true on platforms that deliver the machineconfig out-of-band (e.g. hyperv
# CIDATA seed) — re-applying via the maintenance API would regenerate the
# config without the per-node network patch held in compute/hyperv and
# wipe the static IP, leaving the node on DHCP.
variable "skip_machine_config_apply" {
  description = "When true, skip talos_machine_configuration_apply (config already on the node via out-of-band delivery)."
  type        = bool
  default     = false
}

variable "instance_id" {
  description = "Identity of the underlying compute instance (e.g. container id). Changing it forces the machine config and bootstrap to reapply."
  type        = string
  default     = null
}

variable "apply_after" {
  description = "Opaque ID the config apply waits on, such as another node's health check."
  type        = string
  default     = null
}
