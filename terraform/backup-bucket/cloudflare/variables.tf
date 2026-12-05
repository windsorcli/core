variable "account_id" {
  description = "Cloudflare account that owns the bucket."
  type        = string

  validation {
    condition     = trimspace(var.account_id) != ""
    error_message = "account_id must not be empty."
  }
}

variable "bucket_name" {
  description = "Name of the R2 bucket."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be 3-63 characters of lowercase letters, numbers, and hyphens, and must start and end with a letter or number."
  }
}

variable "location" {
  description = "R2 location hint for the bucket. Null lets Cloudflare choose."
  type        = string
  default     = null

  validation {
    condition     = var.location == null || contains(["apac", "eeur", "enam", "weur", "wnam", "oc"], coalesce(var.location, "none"))
    error_message = "location must be null or one of apac, eeur, enam, weur, wnam, oc."
  }
}

variable "retention_days" {
  description = "Days before an object expires."
  type        = number
  default     = 30

  validation {
    condition     = var.retention_days >= 1 && floor(var.retention_days) == var.retention_days
    error_message = "retention_days must be a whole number of at least 1."
  }
}
