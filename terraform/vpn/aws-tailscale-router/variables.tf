variable "context_id" {
  description = "Windsor context ID, used in resource names."
  type        = string
  default     = ""
}

variable "operation" {
  description = "Windsor-supplied operation context: \"apply\" or \"destroy\". A destroy does not wait for the routers."
  type        = string
  default     = "apply"
}

variable "region" {
  description = "AWS region of the VPC."
  type        = string
  default     = null
}

variable "vpc_id" {
  description = "ID of the VPC. Pipe network/aws-vpc's vpc_id output."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs, one router in each. Subnets MUST have outbound internet access."
  type        = list(string)
  validation {
    condition     = length(var.subnet_ids) > 0
    error_message = "subnet_ids MUST contain at least one subnet."
  }
}

variable "advertise_routes" {
  description = "CIDRs that the routers advertise to the tailnet."
  type        = list(string)
  validation {
    condition     = length(var.advertise_routes) > 0 && alltrue([for cidr in var.advertise_routes : can(cidrhost(cidr, 0))])
    error_message = "advertise_routes MUST contain at least one CIDR, and every entry MUST be a CIDR."
  }
}

variable "hostname_prefix" {
  description = "Prefix of the router device names in the tailnet."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,34}[a-z0-9])?$", var.hostname_prefix))
    error_message = "hostname_prefix MUST be 1 to 36 lowercase letters, digits, or hyphens, and MUST NOT start or end with a hyphen."
  }
}

variable "tags" {
  description = "Tailscale tags of the routers. The OAuth client MUST own them."
  type        = list(string)
  default     = ["tag:router"]
  validation {
    condition     = length(var.tags) > 0 && alltrue([for tag in var.tags : can(regex("^tag:[a-zA-Z][a-zA-Z0-9-]*$", tag))])
    error_message = "tags MUST contain at least one tag of the form tag:name."
  }
}

variable "client_id" {
  description = "ID of a Tailscale OAuth client with write access to Devices Core, Auth Keys, and Federated Identities."
  type        = string
}

variable "client_secret" {
  description = "Secret of the OAuth client."
  type        = string
  sensitive   = true
}

variable "instance_type" {
  description = "arm64 EC2 instance type of each router."
  type        = string
  default     = "t4g.micro"
}
