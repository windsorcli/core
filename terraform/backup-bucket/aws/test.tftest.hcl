mock_provider "aws" {}

variables {
  bucket_name = "windsor-home-backup"
  region      = "us-east-1"
}

run "creates_a_private_encrypted_bucket" {
  command = plan

  assert {
    condition     = aws_s3_bucket.this.bucket == "windsor-home-backup"
    error_message = "The bucket should use bucket_name."
  }

  assert {
    condition     = aws_s3_bucket_public_access_block.this.block_public_acls && aws_s3_bucket_public_access_block.this.block_public_policy && aws_s3_bucket_public_access_block.this.ignore_public_acls && aws_s3_bucket_public_access_block.this.restrict_public_buckets
    error_message = "The bucket should block all public access."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    error_message = "The bucket should use SSE-S3."
  }
}

run "expires_objects_after_retention_days" {
  command = plan

  variables {
    retention_days = 14
  }

  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.this.rule).expiration[0].days == 14
    error_message = "The lifecycle rule should expire objects after retention_days."
  }
}

run "defaults_retention_to_thirty_days" {
  command = plan

  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.this.rule).expiration[0].days == 30
    error_message = "retention_days should default to 30."
  }
}

run "scopes_the_credential_to_the_bucket" {
  command = apply

  assert {
    condition     = aws_iam_user.this.name == "windsor-home-backup-backup"
    error_message = "The IAM user name should derive from bucket_name."
  }

  assert {
    condition     = length(regexall("\"Resource\":\"\\*\"", aws_iam_user_policy.this.policy)) == 0
    error_message = "The user policy should not grant access to every resource."
  }

  assert {
    condition     = strcontains(aws_iam_user_policy.this.policy, aws_s3_bucket.this.arn)
    error_message = "The user policy should name the bucket ARN."
  }
}

run "outputs_the_s3_contract" {
  command = plan

  assert {
    condition     = output.endpoint == "https://s3.us-east-1.amazonaws.com"
    error_message = "The endpoint should be the regional S3 URL."
  }

  assert {
    condition     = output.region == "us-east-1"
    error_message = "The region output should echo region."
  }
}

run "rejects_invalid_inputs" {
  command = plan

  variables {
    bucket_name    = "Bad..Name"
    region         = "nowhere"
    retention_days = 0
  }

  expect_failures = [
    var.bucket_name,
    var.region,
    var.retention_days,
  ]
}
