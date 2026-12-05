# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.29.0"
    }
  }
}

provider "cloudflare" {}

# =============================================================================
# Bucket
# =============================================================================

# The bucket holds backup objects. R2 buckets have no public URL until a domain or the r2.dev subdomain is enabled, and this module enables neither.
resource "cloudflare_r2_bucket" "this" {
  account_id = var.account_id
  name       = var.bucket_name
  location   = var.location
}

# =============================================================================
# Retention
# =============================================================================

# The lifecycle rule deletes objects retention_days after upload and clears abandoned multipart uploads.
resource "cloudflare_r2_bucket_lifecycle" "this" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.this.name

  rules = [{
    id         = "retention"
    enabled    = true
    conditions = { prefix = "" }
    delete_objects_transition = {
      condition = { type = "Age", max_age = var.retention_days * 86400 }
    }
    abort_multipart_uploads_transition = {
      condition = { type = "Age", max_age = 7 * 86400 }
    }
  }]
}

# =============================================================================
# Credential
# =============================================================================

# The permission group IDs are Cloudflare's published IDs for the R2 bucket item read and write groups.
locals {
  r2_bucket_item_write = "2efd5506f9c8494dacb1fa10a3e7d5b6"
  r2_bucket_item_read  = "6a018a9f2fc74eb6b293b0c548f38b39"
  bucket_resource      = "com.cloudflare.edge.r2.bucket.${var.account_id}_default_${cloudflare_r2_bucket.this.name}"
}

# The account token is the S3 credential. Its policy covers this bucket only.
resource "cloudflare_account_token" "this" {
  account_id = var.account_id
  name       = "${var.bucket_name}-backup"

  policies = [{
    effect = "allow"
    permission_groups = [
      { id = local.r2_bucket_item_write },
      { id = local.r2_bucket_item_read },
    ]
    resources = jsonencode({ (local.bucket_resource) = "*" })
  }]
}
