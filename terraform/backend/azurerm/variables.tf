#---------------------------------------------------------------------------------------------------
# General Context
#---------------------------------------------------------------------------------------------------

variable "context_path" {
  type        = string
  description = "The path to the context folder"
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

#---------------------------------------------------------------------------------------------------
# Azure Region and Resource Group
#---------------------------------------------------------------------------------------------------

variable "location" {
  description = "Azure region where resources will be created"
  type        = string
  default     = "eastus2"
}

variable "resource_group_name" {
  description = "Name of the resource group where the storage account will be created"
  type        = string
  default     = ""
}

#---------------------------------------------------------------------------------------------------
# Storage Account
#---------------------------------------------------------------------------------------------------

variable "storage_account_name" {
  description = "Name of the storage account. If not provided, a default name will be generated"
  type        = string
  default     = ""
  validation {
    condition     = length(var.storage_account_name) <= 24
    error_message = "The storage account name must be 24 characters or less."
  }
}

variable "container_name" {
  description = "Name of the blob container for Terraform state"
  type        = string
  default     = ""
}

#---------------------------------------------------------------------------------------------------
# Tags
#---------------------------------------------------------------------------------------------------

variable "tags" {
  description = "Additional tags to apply to resources"
  type        = map(string)
  default     = {}
}

#---------------------------------------------------------------------------------------------------
# Customer Managed Key (CMK) Configuration
#---------------------------------------------------------------------------------------------------

variable "enable_cmk" {
  description = "Enable customer managed key encryption"
  type        = bool
  default     = false
}

variable "key_vault_key_id" {
  description = "The ID of the Key Vault Key to use for CMK encryption"
  type        = string
  default     = ""
}

variable "allow_public_access" {
  description = "Allow public access to the storage account. True leaves the account's existing network rules unchanged."
  type        = bool
  default     = true
}

variable "allowed_ip_ranges" {
  description = "Public IPv4 CIDRs allowed to reach the storage account when allow_public_access is false. The list MUST include the address that runs Terraform."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for c in var.allowed_ip_ranges : can(regex("^[0-9.]+(/([0-9]|[12][0-9]|30|32))?$", c)) && can(cidrhost(strcontains(c, "/") ? c : "${c}/32", 0)) && !can(regex("^(10|192\\.168|172\\.(1[6-9]|2[0-9]|3[01]))\\.", c))])
    error_message = "allowed_ip_ranges must be public IPv4 addresses or CIDRs. Azure storage rejects private ranges and /31."
  }
}
