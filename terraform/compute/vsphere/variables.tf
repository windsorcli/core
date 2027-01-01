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

variable "datacenter" {
  description = "vSphere datacenter name (exact match as shown in the vCenter inventory)"
  type        = string
}

variable "cluster" {
  description = "vSphere compute cluster name. VMs are scheduled onto hosts in this cluster"
  type        = string
}

variable "datastore" {
  description = "Datastore or datastore cluster name where VM disks are placed"
  type        = string
}

variable "network" {
  description = "Port group name the VM primary NIC attaches to (e.g. 'VM Network' or 'vlan-prod-100')"
  type        = string
}

variable "folder" {
  description = "VM folder path relative to the datacenter VM folder root. The folder must already exist. Empty string creates and uses `windsor-<context_id>`"
  type        = string
  default     = ""
}

variable "name_suffix" {
  description = "Suffix appended to each VM name. Output hostnames stay unsuffixed."
  type        = string
  default     = ""
}

variable "resource_pool" {
  description = "Resource pool path relative to the compute cluster. Empty string uses the cluster's root resource pool"
  type        = string
  default     = ""
}

variable "host_system" {
  description = "ESXi host name or IP to place VMs on. Required by the vSphere provider for OVF deployment. Empty string auto-selects the sole host in the datacenter (single-host clusters)."
  type        = string
  default     = ""
}

variable "talos_version" {
  description = "Pinned Talos version (semver, no v-prefix). Required when instances include controlplane or worker roles."
  type        = string
  default     = ""
  validation {
    condition     = var.talos_version == "" || can(regex("^\\d+\\.\\d+\\.\\d+$", var.talos_version))
    error_message = "talos_version should be in semver format like '1.12.6'."
  }
}

variable "generate_machine_secrets" {
  description = "Whether this module generates the Talos machine secrets. When false, cluster/talos generates them."
  type        = bool
  default     = true
}

variable "network_cidr" {
  description = "CIDR block of the port group. Its prefix length goes into each static node address."
  type        = string
  default     = "10.5.0.0/16"

  validation {
    condition     = can(cidrhost(var.network_cidr, 0))
    error_message = "network_cidr must be a CIDR block such as 10.5.0.0/16."
  }
}

variable "vip" {
  description = "Shared IPv4 address of the control planes. The module never reports it as the address of a node."
  type        = string
  default     = ""
}

variable "network_gateway" {
  description = "Default gateway of each static cluster node. Required when a controlplane or worker instance sets ipv4."
  type        = string
  default     = null

  validation {
    condition     = var.network_gateway != null || !anytrue([for i in var.instances : i.ipv4 != null && contains(["controlplane", "worker"], coalesce(i.role, "none"))])
    error_message = "network_gateway is required when a controlplane or worker instance sets ipv4."
  }
}

variable "network_nameservers" {
  description = "DNS resolvers of each cluster node. Empty leaves a DHCP node with the resolvers of its lease."
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

variable "images" {
  description = "Map of image references the module deploys via OVF. Each entry is deployed with ovf_deploy on first apply and ignored on subsequent applies (lifecycle.ignore_changes). Instances reference an image by its map key; when an instance's image field is empty, no OVF deploy is performed and the VM boots from a blank disk. There is no keep-on-destroy option: ovf_deploy has no separate cached-template resource to preserve, unlike compute/hyperv's downloaded VHD — destroying an instance always destroys its VM."
  type = map(object({
    url = string
  }))
  default = {}

  validation {
    condition = alltrue([
      for k, v in var.images : can(regex("^https?://", v.url))
    ])
    error_message = "images: each url must be an http or https URL"
  }
}

variable "instances" {
  description = "List of VM definitions. Use count > 1 to create pools (named {name}-1, {name}-2, …). ipv4 is the starting address; sequential instances increment the host octet. Omit ipv4 for DHCP so the module waits for vmtoolsd to report a guest address. Set image to a key in var.images to deploy from OVA; leave empty for a blank-disk VM. A controlplane or worker instance gets its hostname and address through guestinfo metadata."
  type = list(object({
    name           = string
    count          = optional(number, 1)
    role           = optional(string)
    image          = optional(string)
    cpu            = optional(number, 4)
    memory         = optional(number, 8)  # GiB
    root_disk_size = optional(number, 30) # GiB
    ipv4           = optional(string)
    notes          = optional(string)
  }))
  default = []

  validation {
    condition = alltrue([
      for inst in var.instances : inst.ipv4 == null || inst.count <= 1 || (
        tonumber(split(".", split("/", inst.ipv4)[0])[3]) + (inst.count - 1) <= 255
      )
    ])
    error_message = "instances: ipv4 starting octet plus (count - 1) must not exceed 255"
  }
}
