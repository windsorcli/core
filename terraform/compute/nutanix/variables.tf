# -----------------------------------------------------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------------------------------------------------

variable "context" {
  description = "The windsor context id for this deployment. Typically set implicitly via TF_VAR_context; no need to pass in facet inputs."
  type        = string
  default     = ""
}

variable "context_id" {
  description = "The windsor context id for this deployment. Alias for var.context. Typically set implicitly via TF_VAR_context; no need to pass in facet inputs."
  type        = string
  default     = ""
}

variable "cluster_name" {
  description = "Name of the Prism Element cluster that hosts the VMs."
  type        = string

  validation {
    condition     = var.cluster_name != ""
    error_message = "cluster_name must not be empty."
  }
}

variable "subnet_name" {
  description = "Name of the subnet the VM NICs attach to."
  type        = string

  validation {
    condition     = var.subnet_name != ""
    error_message = "subnet_name must not be empty."
  }
}

variable "nic_model" {
  description = "NIC model of each VM, such as VIRTIO or E1000."
  type        = string
  default     = "VIRTIO"
}

variable "talos_version" {
  description = "Talos version without the leading v (e.g. 1.14.7). Selects the metal ISO release."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.talos_version))
    error_message = "talos_version must look like 1.14.7."
  }
}

variable "image_url" {
  description = "URL the cluster downloads the Talos metal ISO from. Null uses the GitHub release of talos_version. The URL must serve TLS 1.2."
  type        = string
  default     = null

  validation {
    condition     = var.image_url == null ? true : can(regex("^https?://", var.image_url))
    error_message = "image_url must be an http or https URL."
  }
}

variable "ip_wait_duration" {
  description = "How long to wait after VM creation before reading the guest DHCP addresses."
  type        = string
  default     = "90s"
}

variable "name_suffix" {
  description = "Suffix appended to every VM and image name so several contexts can share one cluster."
  type        = string
  default     = ""
}

variable "instances" {
  description = "List of VM definitions. memory and root_disk_size are in GiB. mac_address fixes the NIC MAC so a DHCP server can reserve its address."
  type = list(object({
    name           = string
    role           = string
    cpu            = optional(number, 4)
    memory         = optional(number, 8)
    root_disk_size = optional(number, 30)
    mac_address    = optional(string)
    notes          = optional(string)
  }))
  default = []

  validation {
    condition     = alltrue([for inst in var.instances : contains(["controlplane", "worker"], inst.role)])
    error_message = "instances: role must be 'controlplane' or 'worker'."
  }

  validation {
    condition     = alltrue([for inst in var.instances : inst.root_disk_size >= 10])
    error_message = "instances: root_disk_size must be at least 10 GiB."
  }
}
