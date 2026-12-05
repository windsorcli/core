---
title: cloudflare
description: R2 bucket with an expiry rule and an account token scoped to the bucket.
---

Creates an R2 bucket with an expiry rule for objects older than `retention_days`. An account API token limited to the bucket provides the S3 credential: the access key id is the token id and the secret is the SHA-256 of the token value. The module reads `CLOUDFLARE_API_TOKEN` from the environment, and the token needs permission to create account API tokens.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_cloudflare"></a> [cloudflare](#requirement\_cloudflare) | 5.29.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_cloudflare"></a> [cloudflare](#provider\_cloudflare) | 5.29.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [cloudflare_account_token.this](https://registry.terraform.io/providers/cloudflare/cloudflare/5.29.0/docs/resources/account_token) | resource |
| [cloudflare_r2_bucket.this](https://registry.terraform.io/providers/cloudflare/cloudflare/5.29.0/docs/resources/r2_bucket) | resource |
| [cloudflare_r2_bucket_lifecycle.this](https://registry.terraform.io/providers/cloudflare/cloudflare/5.29.0/docs/resources/r2_bucket_lifecycle) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_account_id"></a> [account\_id](#input\_account\_id) | Cloudflare account that owns the bucket. | `string` | n/a | yes |
| <a name="input_bucket_name"></a> [bucket\_name](#input\_bucket\_name) | Name of the R2 bucket. | `string` | n/a | yes |
| <a name="input_location"></a> [location](#input\_location) | R2 location hint for the bucket. Null lets Cloudflare choose. | `string` | `null` | no |
| <a name="input_retention_days"></a> [retention\_days](#input\_retention\_days) | Days before an object expires. | `number` | `30` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_access_key_id"></a> [access\_key\_id](#output\_access\_key\_id) | Access key ID, which is the ID of the account token. |
| <a name="output_bucket"></a> [bucket](#output\_bucket) | Name of the bucket. |
| <a name="output_endpoint"></a> [endpoint](#output\_endpoint) | S3 API endpoint URL. |
| <a name="output_region"></a> [region](#output\_region) | S3 signing region. R2 accepts only auto. |
| <a name="output_secret_access_key"></a> [secret\_access\_key](#output\_secret\_access\_key) | Secret access key, which is the SHA-256 of the account token value. |
<!-- END_TF_DOCS -->
