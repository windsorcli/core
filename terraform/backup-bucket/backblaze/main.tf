# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    b2 = {
      source  = "Backblaze/b2"
      version = "0.15.0"
    }
  }
}

provider "b2" {}

# =============================================================================
# Bucket
# =============================================================================

# The private bucket holds backup objects. The lifecycle rule hides objects retention_days after upload, and B2 deletes a hidden object a day later.
resource "b2_bucket" "this" {
  bucket_name = var.bucket_name
  bucket_type = "allPrivate"

  lifecycle_rules {
    file_name_prefix              = ""
    days_from_uploading_to_hiding = var.retention_days
    days_from_hiding_to_deleting  = 1
  }
}

# =============================================================================
# Credential
# =============================================================================

# The application key is the S3 credential. It reads and writes this bucket only.
resource "b2_application_key" "this" {
  key_name     = "${var.bucket_name}-backup"
  bucket_ids   = [b2_bucket.this.id]
  capabilities = ["listBuckets", "listFiles", "readFiles", "writeFiles", "deleteFiles"]
}
