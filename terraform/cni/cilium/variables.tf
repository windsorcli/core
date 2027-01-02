variable "cilium_version" {
  description = "Version of the Cilium Helm chart to install."
  type        = string
  # artifact: type=chart name=cilium repo=oci://quay.io/cilium/charts depType=group:cilium
  default = "1.20.6"
  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.cilium_version))
    error_message = "cilium_version must be in X.Y.Z format."
  }
}

variable "chart_repository" {
  description = "Helm repository the Cilium chart is read from. Accepts an oci:// registry address such as oci://registry.example.com/charts or a web address such as https://helm.cilium.io. The chart name stays cilium."
  type        = string
  default     = "oci://quay.io/cilium/charts"
  nullable    = false
  validation {
    condition     = can(regex("^(https?://|oci://).+", var.chart_repository))
    error_message = "chart_repository must start with 'oci://', 'https://', or 'http://'."
  }
}

variable "chart_registry_username" {
  description = "Username for an oci:// chart_repository. Empty means no login."
  type        = string
  default     = ""
  nullable    = false
}

variable "chart_registry_password" {
  description = "Password for chart_registry_username."
  type        = string
  default     = ""
  nullable    = false
  sensitive   = true
}

variable "chart_registry_ca" {
  description = "PEM bundle of the CAs that sign the chart registry certificate. The install Job trusts them and the public CAs."
  type        = string
  default     = ""
  nullable    = false
}

variable "chart_registry_plain_http" {
  description = "Read an oci:// chart_repository over plain HTTP."
  type        = bool
  default     = false
  nullable    = false
}

variable "helm_image" {
  description = "Image for the Job that installs the chart. It must provide helm, kubectl, jq, and sh, and with chart_registry_ca also /etc/ssl/certs/ca-certificates.crt."
  type        = string
  # artifact: type=image name=ghcr.io/windsorcli/utils
  default  = "ghcr.io/windsorcli/utils:1.37.4-r1@sha256:d19a38b1f6e539fe6ca601b3880eb714a0843b8abf1ee7c06b3a2fef4a20f9a8"
  nullable = false
  validation {
    condition     = length(trimspace(var.helm_image)) > 0 && !can(regex("://", var.helm_image))
    error_message = "helm_image must be an image reference with no scheme."
  }
}

variable "control_plane_only" {
  description = "Run the install Job on a node with the node-role.kubernetes.io/control-plane label."
  type        = bool
  default     = false
  nullable    = false
}

variable "image_registry" {
  description = "Registry path the Cilium images are pulled from, without a scheme or trailing slash (e.g. registry.example.com/cilium). The agent, operator, envoy, and certgen images are read from <image_registry>/<image>."
  type        = string
  default     = "quay.io/cilium"
  nullable    = false
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]+)?(/[a-z0-9._-]+)*$", var.image_registry))
    error_message = "image_registry must be a registry host with an optional port and path, with no scheme or trailing slash."
  }
}

variable "image_tags" {
  description = "Tag of each Cilium image the bootstrap install pulls, with its digest. Each tag MUST match the Flux HelmRelease."
  type = object({
    cilium   = string
    operator = string
    envoy    = string
    certgen  = string
  })
  nullable = false
}

variable "k8s_service_host" {
  description = "API server host Cilium and the install Job reach before the eBPF service rules are active. Required when kube_proxy_replacement is true."
  type        = string
  default     = ""
  validation {
    condition     = can(regex("^[A-Za-z0-9.-]*$", var.k8s_service_host))
    error_message = "k8s_service_host must be a hostname or IPv4 address, without scheme or port."
  }
}

variable "k8s_service_port" {
  description = "API server port for k8s_service_host."
  type        = number
  default     = 6443
  validation {
    condition     = var.k8s_service_port >= 1 && var.k8s_service_port <= 65535
    error_message = "k8s_service_port must be between 1 and 65535."
  }
}

variable "kube_proxy_replacement" {
  description = "Replace kube-proxy with Cilium's eBPF implementation. Requires k8s_service_host to be set. Recommended for Talos."
  type        = bool
  default     = true
}

variable "ipam_mode" {
  description = "Cilium IPAM mode. 'kubernetes' uses node CIDR ranges (default, works for Talos). 'eni' uses AWS ENI-based allocation for EKS native networking."
  type        = string
  default     = "kubernetes"
  validation {
    condition     = contains(["kubernetes", "eni", "cluster-pool", "azure"], var.ipam_mode)
    error_message = "ipam_mode must be one of: kubernetes, eni, cluster-pool, azure."
  }
}

variable "privileged" {
  description = "Run the Cilium agent as a privileged container (chart default). Set to false on systems that forbid privileged pods (Talos, hardened distros); the agent will run with an explicit set of Linux capabilities instead."
  type        = bool
  default     = true
}

variable "cgroup_auto_mount" {
  description = "Let Cilium mount the cgroup2 fs at startup (chart default). Set to false on systems that mount cgroups during init (Talos, most systemd-based distros on recent kernels) so Cilium uses the pre-mounted path instead of racing to mount its own."
  type        = bool
  default     = true
}

variable "operator_replicas" {
  description = "Cilium operator replica count. Keep aligned with the Flux-managed HelmRelease so re-runs of this bootstrap don't scale the deployment up or down between Flux reconciles. 1 on physically single-node clusters (operator binds a hostPort, so two replicas can't co-schedule); 2 elsewhere for controller redundancy."
  type        = number
  default     = 2
  validation {
    condition     = var.operator_replicas >= 1 && var.operator_replicas <= 3
    error_message = "operator_replicas must be between 1 and 3."
  }
}
