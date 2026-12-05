variable "bucket_name" {
  description = "Name of the B2 bucket. B2 bucket names are global."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{6,50}$", var.bucket_name)) && !startswith(var.bucket_name, "b2-")
    error_message = "bucket_name must be 6-50 characters of letters, numbers, and hyphens, and must not start with b2-."
  }
}

variable "region" {
  description = "Region of the B2 account, which names the S3 endpoint, such as us-west-004."
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]{3}$", var.region))
    error_message = "region must be a Backblaze region such as us-west-004."
  }
}

variable "retention_days" {
  description = "Days before an object is hidden. B2 deletes it a day later."
  type        = number
  default     = 30

  validation {
    condition     = var.retention_days >= 1 && floor(var.retention_days) == var.retention_days
    error_message = "retention_days must be a whole number of at least 1."
  }
}
