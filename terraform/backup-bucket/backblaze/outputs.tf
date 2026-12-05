output "endpoint" {
  description = "S3 API endpoint URL."
  value       = "https://s3.${var.region}.backblazeb2.com"
}

output "region" {
  description = "Region of the B2 account."
  value       = var.region
}

output "bucket" {
  description = "Name of the bucket."
  value       = b2_bucket.this.bucket_name
}

output "access_key_id" {
  description = "Application key ID."
  value       = b2_application_key.this.application_key_id
}

output "secret_access_key" {
  description = "Application key."
  value       = b2_application_key.this.application_key
  sensitive   = true
}
