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

variable "controlplanes" {
  description = "List of controlplane nodes."
  type = list(object({
    node = string
  }))
  default = []
}

variable "workers" {
  description = "List of worker nodes."
  type = list(object({
    node = string
  }))
  default = []
}

variable "image" {
  description = "Installer image for each node with no entry in controlplane_images or worker_images. An empty image leaves these nodes as they are."
  type        = string
  default     = ""
}

variable "controlplane_images" {
  description = "Installer images of control planes, by index in controlplanes."
  type        = map(string)
  default     = {}
}

variable "worker_images" {
  description = "Installer images of workers, by index in workers."
  type        = map(string)
  default     = {}
}

variable "powercycle_reboot" {
  description = "Use a full ACPI power-cycle reboot instead of the default kexec. Needed on platforms where kexec doesn't reliably register as an offline transition (e.g. nested virtualization)."
  type        = bool
  default     = false
}
