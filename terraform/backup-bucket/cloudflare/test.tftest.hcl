mock_provider "cloudflare" {}

variables {
  account_id  = "acct123"
  bucket_name = "windsor-home-backup"
}

run "creates_the_bucket" {
  command = plan

  assert {
    condition     = cloudflare_r2_bucket.this.name == "windsor-home-backup" && cloudflare_r2_bucket.this.account_id == "acct123"
    error_message = "The bucket should use account_id and bucket_name."
  }
}

run "expires_objects_after_retention_days" {
  command = plan

  variables {
    retention_days = 14
  }

  assert {
    condition     = cloudflare_r2_bucket_lifecycle.this.rules[0].delete_objects_transition.condition.max_age == 14 * 86400
    error_message = "The delete rule should use retention_days in seconds."
  }
}

run "scopes_the_token_to_the_bucket" {
  command = apply

  assert {
    condition     = strcontains(one(cloudflare_account_token.this.policies).resources, "acct123_default_windsor-home-backup")
    error_message = "The token policy should name this bucket only."
  }

  assert {
    condition     = !strcontains(one(cloudflare_account_token.this.policies).resources, "r2.bucket.acct123\":")
    error_message = "The token policy should not cover every bucket in the account."
  }
}

run "outputs_the_s3_contract" {
  command = plan

  assert {
    condition     = output.endpoint == "https://acct123.r2.cloudflarestorage.com"
    error_message = "The endpoint should be the account R2 URL."
  }

  assert {
    condition     = output.region == "auto"
    error_message = "R2 should report the auto region."
  }
}

run "rejects_invalid_inputs" {
  command = plan

  variables {
    account_id     = " "
    bucket_name    = "Bad_Name"
    location       = "mars"
    retention_days = 0
  }

  expect_failures = [
    var.account_id,
    var.bucket_name,
    var.location,
    var.retention_days,
  ]
}
