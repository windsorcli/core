variable "context_path" {
  type        = string
  description = "The path to the context folder, which holds tailnet-policy.hujson"
}

variable "client_id" {
  type        = string
  description = "ID of a Tailscale OAuth client with write access to the policy file and DNS"
  sensitive   = true

  validation {
    condition     = var.client_id != ""
    error_message = "client_id must not be empty."
  }
}

variable "client_secret" {
  type        = string
  description = "Secret of the OAuth client"
  sensitive   = true

  validation {
    condition     = var.client_secret != ""
    error_message = "client_secret must not be empty."
  }
}

variable "magic_dns" {
  type        = bool
  description = "Whether MagicDNS is on"
  default     = true
}

variable "split_nameservers" {
  type        = map(list(string))
  description = "Nameserver addresses by domain. Devices send queries for the domain and its subdomains to them."
  default     = {}
}
