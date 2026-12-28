#---------------------------------------------------------------------------------------------------
# General Context
#---------------------------------------------------------------------------------------------------

variable "context_path" {
  type        = string
  description = "The path to the context folder, where kubeconfig is stored"
  default     = ""
}

variable "context_id" {
  description = "Context ID for the resources"
  type        = string
  validation {
    condition     = var.context_id != null && var.context_id != ""
    error_message = "context_id must be provided and cannot be empty."
  }
}

variable "os_type" {
  description = "Host OS running Terraform. Windsor CLI >= v0.9.0 injects this as TF_VAR_os_type; older CLIs leave it at the unix default"
  type        = string
  default     = "unix"
  validation {
    condition     = contains(["windows", "unix"], var.os_type)
    error_message = "os_type must be \"windows\" or \"unix\"."
  }
}

variable "name" {
  description = "Name prefix for the GKE cluster"
  type        = string
  default     = "cluster"
}

variable "cluster_name" {
  description = "Name of the GKE cluster. If not provided, a default name will be generated"
  type        = string
  default     = ""
}

variable "project_id" {
  description = "GCP project ID the cluster is created in"
  type        = string
  validation {
    condition     = var.project_id != null && var.project_id != ""
    error_message = "project_id must be provided and cannot be empty."
  }
}

variable "region" {
  description = "GCP region for the cluster"
  type        = string
  default     = "us-central1"
}

variable "node_locations" {
  description = "Zones the cluster's own bootstrap pool and every node pool are placed in. GKE creates one instance group per zone listed here, so a fixed-count pool's node_count multiplies by length(node_locations)."
  type        = list(string)
  validation {
    condition     = length(var.node_locations) > 0
    error_message = "node_locations must contain at least one zone."
  }
}

variable "operation" {
  description = "Windsor-supplied operation context: \"apply\" or \"destroy\". Relaxes validation on inputs wired from sibling components, whose values are irrelevant to a delete."
  type        = string
  default     = "apply"
}

#---------------------------------------------------------------------------------------------------
# Networking
#---------------------------------------------------------------------------------------------------

variable "network_id" {
  description = "ID of the VPC network the cluster attaches to. Pipe network/gcp-vpc's network_id output."
  type        = string
  default     = null
  validation {
    condition     = var.operation == "destroy" || (var.network_id != null && var.network_id != "")
    error_message = "network_id is required; pipe network/gcp-vpc's network_id output."
  }
}

variable "subnetwork_id" {
  description = "ID of the private subnet nodes attach to. Pipe network/gcp-vpc's private_subnet_id output."
  type        = string
  default     = null
  validation {
    condition     = var.operation == "destroy" || (var.subnetwork_id != null && var.subnetwork_id != "")
    error_message = "subnetwork_id is required; pipe network/gcp-vpc's private_subnet_id output."
  }
}

variable "master_ipv4_cidr_block" {
  description = "A /28 CIDR block for the private control plane's internal address, disjoint from every subnet in the VPC"
  type        = string
  default     = "172.16.0.0/28"
}

variable "pod_ipv4_cidr_block" {
  description = "CIDR block for the cluster's pod range. Must not overlap any other range in the VPC."
  type        = string
  default     = "172.20.0.0/14"
}

variable "service_ipv4_cidr_block" {
  description = "CIDR block for the cluster's Service range. Must not overlap any other range in the VPC."
  type        = string
  default     = "172.24.0.0/20"
}

variable "authorized_networks" {
  description = "IPv4 CIDRs allowed to reach the control plane's public endpoint. The list MUST include the address that runs Terraform."
  type        = list(string)
  default     = ["0.0.0.0/0"]
  validation {
    condition     = length(var.authorized_networks) > 0 && alltrue([for c in var.authorized_networks : can(regex("^[0-9.]+/[0-9]+$", c)) && can(cidrhost(c, 0))])
    error_message = "authorized_networks must be a non-empty list of IPv4 CIDRs."
  }
}

variable "enable_private_endpoint" {
  description = "Removes the public IP endpoint and opens the IAM-authorized DNS endpoint. authorized_networks is ignored when true."
  type        = bool
  default     = false
  nullable    = false
}

#---------------------------------------------------------------------------------------------------
# Cluster
#---------------------------------------------------------------------------------------------------

variable "kubernetes_version" {
  description = "Minimum Kubernetes version for the control plane, such as '1.36'. Must be available in the release channel. Null leaves the channel default."
  type        = string
  # renovate: datasource=endoflife-date depName=google-kubernetes-engine package=google-kubernetes-engine
  default  = "1.36"
  nullable = true
  validation {
    condition     = var.kubernetes_version == null || can(regex("^1\\.\\d+(\\.\\d+(-gke\\.\\d+)?)?$", var.kubernetes_version))
    error_message = "kubernetes_version must look like '1.36' or '1.36.2-gke.2064000'."
  }
}

variable "release_channel" {
  description = "GKE release channel: RAPID, REGULAR, or STABLE"
  type        = string
  default     = "REGULAR"
  validation {
    condition     = contains(["RAPID", "REGULAR", "STABLE"], var.release_channel)
    error_message = "release_channel must be one of: RAPID, REGULAR, STABLE."
  }
}

#---------------------------------------------------------------------------------------------------
# System Node Pool
#---------------------------------------------------------------------------------------------------

variable "system_node_pool" {
  description = "Configuration for the system node pool. Fields default independently, so a caller can override just node_count. machine_type is a fallback-ordered list, same semantics as class_machine_types: the primary keeps the pool's configured size, and each additional entry backs a fallback pool GKE's autoscaler can fall over to when the primary is out of capacity."
  type = object({
    machine_type        = optional(list(string), ["e2-standard-2", "n2d-standard-2", "n2-standard-2"])
    disk_size_gb        = optional(number, 50)
    node_count          = optional(number, 1)
    autoscaling_enabled = optional(bool, false)
    min_count           = optional(number, 1)
    max_count           = optional(number, 3)
    auto_repair         = optional(bool, true)
  })
  default = {}

  validation {
    condition     = length(var.system_node_pool.machine_type) > 0
    error_message = "system_node_pool.machine_type must contain at least one machine type."
  }
}

#---------------------------------------------------------------------------------------------------
# Workload Identity for cert-manager and external-dns
#---------------------------------------------------------------------------------------------------

variable "create_cert_manager_identity" {
  description = "Whether to provision a Google Service Account, Workload Identity binding, and roles/dns.admin grants for cert-manager's cloudDNS ACME DNS-01 solver. Enable when cert-manager will issue ACME certificates against a Cloud DNS zone."
  type        = bool
  default     = false
}

variable "cert_manager_dns_zone_names" {
  description = "Names of the Cloud DNS managed zones cert-manager is allowed to write ACME challenge records to. The roles/dns.admin grant is scoped to these zones — leave empty when create_cert_manager_identity is false."
  type        = list(string)
  default     = []
}

variable "create_external_dns_identity" {
  description = "Whether to provision a Google Service Account, Workload Identity binding, and roles/dns.admin grants for external-dns. Enable when external-dns will publish records to a Cloud DNS zone."
  type        = bool
  default     = true
}

variable "external_dns_dns_zone_names" {
  description = "Names of the Cloud DNS managed zones external-dns is allowed to manage records in. The roles/dns.admin grant is scoped to these zones — leave empty when create_external_dns_identity is false."
  type        = list(string)
  default     = []
}

#---------------------------------------------------------------------------------------------------
# Portable User Pools
#---------------------------------------------------------------------------------------------------

variable "pools" {
  description = "Portable user-pool definitions, keyed by pool name; mirrors the AWS-EKS/AKS pools input. Empty falls back to one autoscaling general pool. Autoscaling defaults on (min 1, max 3) for every class except system."
  type = map(object({
    class          = string
    count          = number
    lifecycle      = optional(string, "on-demand")
    instance_types = optional(list(string))
    root_disk_size = optional(number)
    autoscaling = optional(object({
      enabled = optional(bool)
      min     = optional(number)
      max     = optional(number)
    }))
    labels = optional(map(string), {})
    taints = optional(list(object({
      key    = string
      value  = optional(string)
      effect = string
    })), [])
    auto_repair = optional(bool, true)
  }))
  default = {}

  validation {
    condition = alltrue([
      for k, v in var.pools : contains(
        ["system", "general", "compute", "memory", "storage", "gpu", "arm64"],
        v.class
      )
    ])
    error_message = "Each pool's class must be one of: system, general, compute, memory, storage, gpu, arm64."
  }

  validation {
    condition = alltrue([
      for k, v in var.pools :
      contains(["on-demand", "spot"], v.lifecycle)
    ])
    error_message = "Each pool's lifecycle must be 'on-demand' or 'spot'."
  }

  validation {
    condition     = alltrue([for k, v in var.pools : v.count >= 0])
    error_message = "Each pool's count must be >= 0."
  }

  validation {
    condition = alltrue([
      for k, v in var.pools :
      try(v.autoscaling.min <= v.autoscaling.max, true)
    ])
    error_message = "Each pool's autoscaling.min must be <= autoscaling.max."
  }

  validation {
    condition = alltrue([
      for k, v in var.pools :
      v.autoscaling == null ? true : (
        v.autoscaling.enabled == false
        || (v.autoscaling.enabled == null && v.class == "system")
        || (v.count >= coalesce(v.autoscaling.min, min(v.count, 1)) && v.count <= coalesce(v.autoscaling.max, max(v.count, 3)))
      )
    ])
    error_message = "When a pool autoscales (explicitly or by class default), count must be within [min, max]."
  }

  # GKE node pool names: 1-40 chars, lowercase alphanumeric and hyphens,
  # must start with a letter.
  validation {
    condition     = alltrue([for k, v in var.pools : can(regex("^[a-z][-a-z0-9]{0,39}$", k))])
    error_message = "Each pool name (map key) must be 1-40 characters, lowercase alphanumeric and hyphens, and begin with a letter (GKE node pool naming rule)."
  }

  # pools_resolved (main.tf) names each machine-type fallback
  # "<pool>-<machine-type>" — a pool named "<other-pool>-<anything>" could
  # always collide with some fallback key generated from that other pool's
  # class_machine_types list and get silently overwritten by merge().
  validation {
    condition = alltrue([
      for k, v in var.pools : !anytrue([
        for k2, v2 in var.pools : k2 != k && startswith(k, "${k2}-")
      ])
    ])
    error_message = "A pool name may not start with another pool's name followed by a hyphen (e.g. \"general\" and \"general-big\") — that pattern is reserved for machine-type fallback pools generated from class_machine_types."
  }
}

variable "class_machine_types" {
  description = "GCE machine type list per portable pool class, in fallback order. An autoscaling pool creates one node pool per entry, falling over to the next on a capacity failure; a fixed-count pool only uses the first. A pool's explicit instance_types overrides this map with the same semantics. Overriding requires all seven class keys — partial overrides are rejected at validate time."
  type        = map(list(string))
  default = {
    system  = ["e2-standard-2", "n2d-standard-2", "n2-standard-2"]
    general = ["e2-standard-4", "n2d-standard-4", "n2-standard-4"]
    compute = ["c2-standard-4", "c2-standard-8", "c2-standard-16"]
    memory  = ["n2-highmem-4", "n2-highmem-8"]
    storage = ["n2-standard-8", "n2-standard-16"]
    gpu     = ["g2-standard-4", "g2-standard-8"]
    arm64   = ["t2a-standard-4", "t2a-standard-8"]
  }

  validation {
    condition = alltrue([
      for c in ["system", "general", "compute", "memory", "storage", "gpu", "arm64"] :
      contains(keys(var.class_machine_types), c) && length(lookup(var.class_machine_types, c, [])) > 0
    ])
    error_message = "class_machine_types must contain a non-empty list for every pool class: system, general, compute, memory, storage, gpu, arm64."
  }
}
