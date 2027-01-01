variable "context_path" {
  type        = string
  description = "The path to the context folder, where kubeconfig and talosconfig are stored"
  default     = ""
}

variable "talos_version" {
  description = "The talos version to deploy."
  type        = string
  validation {
    condition     = can(regex("^\\d+\\.\\d+\\.\\d+$", var.talos_version))
    error_message = "The Talos version should be in semantic version format like '1.7.6'."
  }
}

variable "extensions" {
  description = "Talos Image Factory extension names to install (e.g. [\"siderolabs/iscsi-tools\"])."
  type        = list(string)
  default     = []
}

variable "base_extensions" {
  description = "Talos Image Factory extension names the schematic always holds. They do not trigger an upgrade on their own."
  type        = list(string)
  default     = []
}

variable "platform" {
  description = "Talos platform of the nodes, which picks the Image Factory installer for a node without an overlay or install_image."
  type        = string
  default     = "metal"
  validation {
    condition     = contains(["metal", "nocloud", "vmware"], var.platform)
    error_message = "platform must be \"metal\", \"nocloud\", or \"vmware\"."
  }
}

variable "controlplanes" {
  description = "List of controlplane nodes to upgrade. Only node is required. A node's overlay adds its board overlay to the extensions schematic. A node's install_image replaces the extensions installer and MUST carry the extensions. A node's platform replaces var.platform. A node's extensions join var.extensions in that node's schematic."
  type = list(object({
    node          = string
    endpoint      = optional(string)
    install_image = optional(string)
    platform      = optional(string)
    extensions    = optional(list(string), [])
    overlay = optional(object({
      name  = string
      image = string
    }))
  }))
  default = []

  validation {
    condition     = alltrue([for n in var.controlplanes : n.platform == null || contains(["metal", "nocloud", "vmware"], n.platform)])
    error_message = "Each node's platform must be \"metal\", \"nocloud\", or \"vmware\"."
  }
}

variable "workers" {
  description = "List of worker nodes to upgrade. Only node is required. A node's overlay adds its board overlay to the extensions schematic. A node's install_image replaces the extensions installer and MUST carry the extensions. A node's platform replaces var.platform. A node's extensions join var.extensions in that node's schematic."
  type = list(object({
    node          = string
    endpoint      = optional(string)
    install_image = optional(string)
    platform      = optional(string)
    extensions    = optional(list(string), [])
    overlay = optional(object({
      name  = string
      image = string
    }))
  }))
  default = []

  validation {
    condition     = alltrue([for n in var.workers : n.platform == null || contains(["metal", "nocloud", "vmware"], n.platform)])
    error_message = "Each node's platform must be \"metal\", \"nocloud\", or \"vmware\"."
  }
}

variable "controlplane_extensions" {
  description = "Extension names for each control plane, by index in var.controlplanes. Each list joins that node's extensions."
  type        = list(list(string))
  default     = []
}

variable "worker_extensions" {
  description = "Extension names for each worker, by index in var.workers. Each list joins that node's extensions."
  type        = list(list(string))
  default     = []
}

variable "powercycle_reboot" {
  description = "Use a full ACPI power-cycle reboot instead of the default kexec. Needed on platforms where kexec doesn't reliably register as an offline transition (e.g. nested virtualization)."
  type        = bool
  default     = false
}
