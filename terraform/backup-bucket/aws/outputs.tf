output "endpoint" {
  description = "S3 API endpoint URL."
  value       = "https://s3.${var.region}.amazonaws.com"
}

output "region" {
  description = "Region of the bucket."
  value       = var.region
}

output "bucket" {
  description = "Name of the bucket."
  value       = aws_s3_bucket.this.id
}

output "access_key_id" {
  description = "Access key ID of the bucket-scoped IAM user."
  value       = aws_iam_access_key.this.id
}

output "secret_access_key" {
  description = "Secret access key of the bucket-scoped IAM user."
  value       = aws_iam_access_key.this.secret
  sensitive   = true
}
