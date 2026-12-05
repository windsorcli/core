mock_provider "b2" {}

variables {
  bucket_name = "windsor-home-backup"
  region      = "us-west-004"
}

run "creates_a_private_bucket" {
  command = plan

  assert {
    condition     = b2_bucket.this.bucket_type == "allPrivate"
    error_message = "The bucket should be allPrivate."
  }
}

run "hides_objects_after_retention_days" {
  command = plan

  variables {
    retention_days = 14
  }

  assert {
    condition     = one(b2_bucket.this.lifecycle_rules).days_from_uploading_to_hiding == 14 && one(b2_bucket.this.lifecycle_rules).days_from_hiding_to_deleting == 1
    error_message = "The lifecycle rule should hide after retention_days and delete a day later."
  }
}

run "limits_the_key_to_the_bucket" {
  command = plan

  assert {
    condition     = length(b2_application_key.this.bucket_ids) == 1
    error_message = "The application key should name one bucket."
  }

  assert {
    condition     = !contains(b2_application_key.this.capabilities, "deleteBuckets") && !contains(b2_application_key.this.capabilities, "writeBucketRetentions")
    error_message = "The application key should not manage buckets."
  }
}

run "outputs_the_s3_contract" {
  command = plan

  assert {
    condition     = output.endpoint == "https://s3.us-west-004.backblazeb2.com"
    error_message = "The endpoint should be the regional S3 URL."
  }

  assert {
    condition     = output.region == "us-west-004"
    error_message = "The region output should echo region."
  }
}

run "rejects_invalid_inputs" {
  command = plan

  variables {
    bucket_name    = "b2-bad"
    region         = "west"
    retention_days = 0
  }

  expect_failures = [
    var.bucket_name,
    var.region,
    var.retention_days,
  ]
}
