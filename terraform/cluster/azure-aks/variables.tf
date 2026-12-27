#-----------------------------------------------------------------------------------------------------------------------
# Variables
#-----------------------------------------------------------------------------------------------------------------------

variable "admin_object_ids" {
  type        = list(string)
  description = "List of Azure AD Object IDs (User or Group) to assign 'Azure Kubernetes Service RBAC Cluster Admin' role. Required when local_account_disabled is true to ensure access."
  default     = []
}

variable "context_path" {
  type        = string
  description = "The path to the context folder, where kubeconfig is stored"
  default     = ""
}

variable "context_id" {
  description = "Context ID for the resources"
  type        = string
  default     = null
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
  description = "Name of the resource"
  type        = string
  default     = "cluster"
}

variable "resource_group_name" {
  description = "Name of the resource group"
  type        = string
  default     = null
}

variable "cluster_name" {
  description = "Name of the AKS cluster"
  type        = string
  default     = null
}

variable "operation" {
  description = "Windsor-supplied operation context: \"apply\" or \"destroy\". Relaxes validation on inputs wired from sibling components, whose values are irrelevant to a delete."
  type        = string
  default     = "apply"
}

variable "private_subnet_ids" {
  description = "Private subnet IDs the AKS node pools attach to. The inline default (system) pool uses the first; user pools use the last. Pipe network/azure-vnet's private_subnet_ids output."
  type        = list(string)
  default     = null
  validation {
    condition     = var.operation == "destroy" || try(length(var.private_subnet_ids), 0) > 0
    error_message = "private_subnet_ids is required and must be non-empty; pipe network/azure-vnet's private_subnet_ids output, e.g. inputs.private_subnet_ids = terraform_output('network', 'private_subnet_ids') in the platform-azure facet."
  }
}

variable "region" {
  description = "Region for the resources"
  type        = string
  default     = "eastus"
}

variable "kubernetes_version" {
  description = "Version of Kubernetes to use"
  type        = string
  # renovate: datasource=endoflife-date depName=azure-kubernetes-service package=azure-kubernetes-service
  default = "1.36"
  validation {
    condition     = can(regex("^1\\.\\d+$", var.kubernetes_version))
    error_message = "The Kubernetes version should be in version format like '1.34'."
  }
}

variable "availability_zones" {
  description = "Availability zones every node pool is placed in. Null places nodes without a zone constraint; a list (e.g. [\"1\",\"2\",\"3\"]) spreads them across those zones."
  type        = list(string)
  default     = null
}

variable "default_node_pool" {
  description = "Configuration for the default node pool. Fields default independently, so a caller can override just node_count."
  type = object({
    # D2s_v3 (2 vCPU / 8 GB) for broad availability: the Dsv5 family must be
    # enabled per subscription+region and is absent from restricted offers
    # (sponsored/free), where AKS create fails with "VM size not allowed".
    # Dsv3 is GA in effectively every region. System pool stays small —
    # only_critical_addons_enabled puts a CriticalAddonsOnly:NoSchedule taint
    # on it, so user workloads avoid it; this pool only hosts cluster operators.
    name                         = optional(string, "system")
    vm_size                      = optional(string, "Standard_D2s_v3")
    os_disk_type                 = optional(string, "Managed")
    max_pods                     = optional(number, 48)
    host_encryption_enabled      = optional(bool, true)
    min_count                    = optional(number, 1)
    max_count                    = optional(number, 3)
    node_count                   = optional(number, 1)
    only_critical_addons_enabled = optional(bool, true)
    upgrade_settings = optional(object({
      drain_timeout_in_minutes      = number
      max_surge                     = string
      node_soak_duration_in_minutes = number
      }), {
      drain_timeout_in_minutes      = 30
      max_surge                     = "10%"
      node_soak_duration_in_minutes = 10
    })
  })
  default = {}
}

variable "pools" {
  description = "Portable user-pool definitions, keyed by pool name; mirrors the AWS-EKS pools input. Empty falls back to one autoscaling general pool. Autoscaling defaults on (min 1, max 3) for every class except system. A class: system entry gets AKS's native System pool mode, alongside the always-on default_node_pool, and a CriticalAddonsOnly=true:NoSchedule taint unless it declares one."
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

  # Effective enabled mirrors the module default (explicit wins, else every
  # class but system autoscales), and the bound defaults are count-aware to
  # match it — so this only rejects explicit bounds that exclude count.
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

  # AKS Linux node pool names: 1-12 chars, lowercase alphanumeric, must start
  # with a letter. The API rejects hyphens / underscores / mixed case with an
  # opaque error at apply time; catching it at validate makes the failure
  # legible. (Windows pools have a stricter 1-6 limit but Windsor doesn't
  # provision them.)
  validation {
    condition     = alltrue([for k, v in var.pools : can(regex("^[a-z][a-z0-9]{0,11}$", k))])
    error_message = "Each pool name (map key) must be 1-12 lowercase alphanumeric characters and begin with a letter (AKS Linux node pool naming rule)."
  }
}

variable "class_instance_types" {
  description = "Default Azure VM size list per portable pool class. AKS pools accept a single SKU per pool — only the first entry is used; remaining entries document an operator preference order rather than an AKS-enforced fallback (the AWS-EKS equivalent does take a list at the API level). A pool's explicit instance_types overrides this map. When overriding this variable, all seven class keys must be supplied — partial overrides are rejected at validate time."
  type        = map(list(string))
  # Intel/AMD classes pin the v3 generation for broad availability: the Dsv5 /
  # Esv5 families need per-subscription+region enablement and are absent from
  # restricted offers (sponsored/free), where AKS create fails with "VM size
  # not allowed". arm64 stays on v5 — Ampere has no v3 generation.
  default = {
    system  = ["Standard_D2s_v3", "Standard_D2as_v3", "Standard_D4s_v3", "Standard_D4as_v3"]
    general = ["Standard_D4s_v3", "Standard_D4as_v3", "Standard_D8s_v3", "Standard_D8as_v3"]
    compute = ["Standard_F4s_v2", "Standard_F8s_v2", "Standard_F16s_v2"]
    memory  = ["Standard_E4s_v3", "Standard_E4as_v3", "Standard_E8s_v3"]
    storage = ["Standard_L8s_v3", "Standard_L16s_v3"]
    gpu     = ["Standard_NC4as_T4_v3", "Standard_NC8as_T4_v3"]
    arm64   = ["Standard_D2pds_v5", "Standard_D4pds_v5", "Standard_E4pds_v5"]
  }

  validation {
    condition = alltrue([
      for c in ["system", "general", "compute", "memory", "storage", "gpu", "arm64"] :
      contains(keys(var.class_instance_types), c) && length(lookup(var.class_instance_types, c, [])) > 0
    ])
    error_message = "class_instance_types must contain a non-empty list for every pool class: system, general, compute, memory, storage, gpu, arm64."
  }
}

variable "role_based_access_control_enabled" {
  type        = bool
  description = "Whether to enable role-based access control for the AKS cluster"
  default     = true
}

variable "auto_scaler_profile" {
  type = object({
    balance_similar_node_groups      = bool
    max_graceful_termination_sec     = number
    scale_down_delay_after_add       = string
    scale_down_delay_after_delete    = string
    scale_down_delay_after_failure   = string
    scan_interval                    = string
    scale_down_unneeded              = string
    scale_down_unready               = string
    scale_down_utilization_threshold = string
  })
  description = "Configuration for the AKS cluster's auto-scaler"
  default = {
    balance_similar_node_groups      = true
    max_graceful_termination_sec     = 600
    scale_down_delay_after_add       = "10m"
    scale_down_delay_after_delete    = "10s"
    scale_down_delay_after_failure   = "3m"
    scan_interval                    = "10s"
    scale_down_unneeded              = "10m"
    scale_down_unready               = "20m"
    scale_down_utilization_threshold = "0.5"
  }
}

variable "workload_autoscaler_profile" {
  type = object({
    keda_enabled                    = bool
    vertical_pod_autoscaler_enabled = bool
  })
  description = "Configuration for the AKS cluster's workload autoscaler"
  default = {
    keda_enabled                    = false
    vertical_pod_autoscaler_enabled = false
  }
}

variable "automatic_upgrade_channel" {
  type        = string
  description = "The automatic upgrade channel for the AKS cluster"
  default     = "stable"
}

variable "sku_tier" {
  type        = string
  description = "The SKU tier for the AKS cluster"
  default     = "Standard"
}

variable "private_cluster_enabled" {
  type        = bool
  description = "Whether to enable private cluster for the AKS cluster"
  default     = false
}

variable "azure_policy_enabled" {
  type        = bool
  description = "Whether to enable Azure Policy for the AKS cluster"
  default     = true
}

variable "local_account_disabled" {
  type        = bool
  description = "Whether to disable local accounts for the AKS cluster"
  default     = true
}

variable "authorized_ip_ranges" {
  type        = set(string)
  description = "IPv4 CIDRs allowed to reach the API server. The set MUST include the address that runs Terraform. If null, allows all."
  default     = null
  validation {
    condition     = var.authorized_ip_ranges == null ? true : length(var.authorized_ip_ranges) > 0 && alltrue([for c in var.authorized_ip_ranges : can(regex("^[0-9.]+/[0-9]+$", c)) && can(cidrhost(c, 0))])
    error_message = "authorized_ip_ranges must be null or a non-empty set of IPv4 CIDRs."
  }
}

variable "egress_ip_addresses" {
  type        = list(string)
  description = "Public IPv4 addresses the nodes egress from, added to authorized_ip_ranges when it is set."
  default     = []
}

variable "public_network_access_enabled" {
  type        = bool
  description = "Whether to enable public network access for the AKS cluster"
  default     = true
}

variable "network_acls_default_action" {
  type        = string
  description = "The default action for the AKS cluster's network ACLs"
  default     = "Allow"
}

variable "network_acls_ip_rules" {
  type        = list(string)
  description = "Public IPv4 CIDRs allowed to reach the key vault. The list MUST include the address that runs Terraform when network_acls_default_action is Deny."
  default     = []
  validation {
    condition     = alltrue([for c in var.network_acls_ip_rules : can(regex("^[0-9.]+/[0-9]+$", c)) && can(cidrhost(c, 0)) && !can(regex("^(10|192\\.168|172\\.(1[6-9]|2[0-9]|3[01]))\\.", c))])
    error_message = "network_acls_ip_rules must be public IPv4 CIDRs. Azure rejects private ranges."
  }
}

variable "expiration_date" {
  type        = string
  description = "The expiration date for the AKS cluster's key vault"
  default     = null
}

variable "soft_delete_retention_days" {
  type        = number
  description = "The number of days to retain the AKS cluster's key vault"
  default     = 7
}

variable "tags" {
  description = "Tags to apply to the resources"
  type        = map(string)
  default     = {}
}

variable "service_cidr" {
  description = "CIDR block for Kubernetes services"
  type        = string
  default     = "10.96.0.0/16"
}

variable "dns_service_ip" {
  description = "IP address for Kubernetes DNS service"
  type        = string
  default     = "10.96.0.10"
}

variable "endpoint_private_access" {
  description = "Whether to enable private access to the Kubernetes API server"
  type        = bool
  default     = false
}

variable "disk_encryption_enabled" {
  description = "Whether to enable disk encryption using Customer-Managed Keys (CMK) for the AKS cluster"
  type        = bool
  default     = true
}

variable "key_vault_key_id" {
  description = "The ID of an existing Key Vault key to use for disk encryption. If null, a new key will be created."
  type        = string
  default     = null
}

variable "outbound_type" {
  description = "The outbound (egress) routing method which should be used for this Kubernetes Cluster."
  type        = string
  default     = "userAssignedNATGateway"
  validation {
    condition     = contains(["loadBalancer", "userDefinedRouting", "managedNATGateway", "userAssignedNATGateway"], var.outbound_type)
    error_message = "The outbound_type must be one of: loadBalancer, userDefinedRouting, managedNATGateway, userAssignedNATGateway."
  }
}

variable "enable_volume_snapshots" {
  description = "Enable volume snapshot permissions for the kubelet identity. Set to false to use minimal permissions if volume snapshots are not needed."
  type        = bool
  default     = true
}

variable "oidc_issuer_enabled" {
  description = "Enable OIDC issuer for the AKS cluster"
  type        = bool
  default     = true
}

variable "workload_identity_enabled" {
  description = "Enable Workload Identity for the AKS cluster"
  type        = bool
  default     = true
}

variable "diagnostic_log_categories" {
  type        = set(string)
  description = "Set of log categories to send to Log Analytics. Default excludes expensive 'kube-audit'"
  default = [
    "kube-audit-admin",
    "kube-controller-manager",
    "cluster-autoscaler",
    "guard",
    "kube-scheduler"
  ]
}

variable "diagnostic_log_retention_days" {
  type        = number
  description = "Number of days to retain diagnostic logs. If null, uses the Log Analytics Workspace default retention period."
  default     = null
}

variable "container_insights_enabled" {
  type        = bool
  description = "Enable Azure Monitor Container Insights for collecting container logs, Kubernetes events, and pod/node inventory. Disable for cost-sensitive dev/test environments or when using alternative monitoring solutions."
  default     = false
}

variable "image_cleaner_enabled" {
  description = "Enable Image Cleaner for the AKS cluster"
  type        = bool
  default     = true
}

variable "image_cleaner_interval_hours" {
  description = "Interval in hours for Image Cleaner to run"
  type        = number
  default     = 48
}

variable "create_cert_manager_identity" {
  description = "Whether to provision a User-Assigned Managed Identity, DNS Zone Contributor role assignments, and Federated Identity Credential for cert-manager's azureDNS ACME DNS-01 solver. Enable when cert-manager will issue ACME certificates against an Azure DNS zone."
  type        = bool
  default     = false
}

variable "cert_manager_dns_zone_ids" {
  description = "Full Azure resource IDs of DNS zones cert-manager is allowed to write ACME challenge records to. The DNS Zone Contributor role assignment is scoped to these zones — leave empty when create_cert_manager_identity is false."
  type        = list(string)
  default     = []
}

variable "create_external_dns_identity" {
  description = "Whether to provision a User-Assigned Managed Identity, DNS Zone Contributor role assignments, and Federated Identity Credential for external-dns. Enable when external-dns will publish records to an Azure DNS zone."
  type        = bool
  default     = true
}

variable "external_dns_dns_zone_ids" {
  description = "Full Azure resource IDs of DNS zones external-dns is allowed to manage records in. The DNS Zone Contributor role assignment is scoped to these zones — leave empty when create_external_dns_identity is false."
  type        = list(string)
  default     = []
}

variable "kubelogin_mode" {
  description = "Login mode for kubelogin convert-kubeconfig. If set, converts the kubeconfig to use this login mode. Valid values: devicecode, interactive, spn, ropc, msi, azurecli, azd, workloadidentity, azurepipelines. Leave empty to skip conversion and use the default devicecode mode from Azure."
  type        = string
  default     = ""
  validation {
    condition = var.kubelogin_mode == "" || contains([
      "devicecode",
      "interactive",
      "spn",
      "ropc",
      "msi",
      "azurecli",
      "azd",
      "workloadidentity",
      "azurepipelines"
    ], var.kubelogin_mode)
    error_message = "kubelogin_mode must be empty or one of: devicecode, interactive, spn, ropc, msi, azurecli, azd, workloadidentity, azurepipelines."
  }
}

