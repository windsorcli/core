# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.68.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = merge(var.tags, { ManagedBy = "Terraform" })
  }
}

# =============================================================================
# Bucket
# =============================================================================

# The bucket holds backup objects. Destroy removes the objects with it.
resource "aws_s3_bucket" "this" {
  # checkov:skip=CKV2_AWS_62:Event notifications are not needed for a backup bucket
  # checkov:skip=CKV_AWS_144:Cross-region replication is not required for a backup bucket
  # checkov:skip=CKV_AWS_18:Access logging needs a log bucket that this module does not create
  # checkov:skip=CKV_AWS_145:Objects use SSE-S3, which the encryption configuration sets
  bucket        = var.bucket_name
  force_destroy = true
}

# The public access block rejects every public ACL and policy on the bucket.
resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# The encryption configuration encrypts every object with SSE-S3.
resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# The bucket policy denies requests over plain HTTP.
resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.this.arn, "${aws_s3_bucket.this.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.this]
}

# =============================================================================
# Retention
# =============================================================================

# The lifecycle rule expires objects after retention_days and clears abandoned multipart uploads.
resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "retention"
    status = "Enabled"

    filter {}

    expiration {
      days = var.retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# =============================================================================
# Credential
# =============================================================================

# The IAM user is the identity of the backup writer. Its policy covers this bucket only.
resource "aws_iam_user" "this" {
  name = "${var.bucket_name}-backup"
}

# The user policy allows object reads, writes, and deletes in the bucket and listing of the bucket.
resource "aws_iam_user_policy" "this" {
  name = "bucket-access"
  user = aws_iam_user.this.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
        Resource = aws_s3_bucket.this.arn
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts"
        ]
        Resource = "${aws_s3_bucket.this.arn}/*"
      }
    ]
  })
}

# The access key is the S3 credential the backup writer uses.
resource "aws_iam_access_key" "this" {
  user = aws_iam_user.this.name
}
