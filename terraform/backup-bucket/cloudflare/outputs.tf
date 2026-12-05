output "endpoint" {
  description = "S3 API endpoint URL."
  value       = "https://${var.account_id}.r2.cloudflarestorage.com"
}

output "region" {
  description = "S3 signing region. R2 accepts only auto."
  value       = "auto"
}

output "bucket" {
  description = "Name of the bucket."
  value       = cloudflare_r2_bucket.this.name
}

output "access_key_id" {
  description = "Access key ID, which is the ID of the account token."
  value       = cloudflare_account_token.this.id
}

output "secret_access_key" {
  description = "Secret access key, which is the SHA-256 of the account token value."
  value       = sha256(cloudflare_account_token.this.value)
  sensitive   = true
}
