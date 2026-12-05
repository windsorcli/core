---
title: backblaze
description: B2 bucket with an expiry rule and an application key scoped to the bucket.
---

Creates a private B2 bucket where files are hidden after `retention_days` and deleted a day later. An application key limited to the bucket provides the S3 credential. The module reads `B2_APPLICATION_KEY_ID` and `B2_APPLICATION_KEY` from the environment.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_b2"></a> [b2](#requirement\_b2) | 0.15.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_b2"></a> [b2](#provider\_b2) | 0.15.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [b2_application_key.this](https://registry.terraform.io/providers/Backblaze/b2/0.15.0/docs/resources/application_key) | resource |
| [b2_bucket.this](https://registry.terraform.io/providers/Backblaze/b2/0.15.0/docs/resources/bucket) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_bucket_name"></a> [bucket\_name](#input\_bucket\_name) | Name of the B2 bucket. B2 bucket names are global. | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | Region of the B2 account, which names the S3 endpoint, such as us-west-004. | `string` | n/a | yes |
| <a name="input_retention_days"></a> [retention\_days](#input\_retention\_days) | Days before an object is hidden. B2 deletes it a day later. | `number` | `30` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_access_key_id"></a> [access\_key\_id](#output\_access\_key\_id) | Application key ID. |
| <a name="output_bucket"></a> [bucket](#output\_bucket) | Name of the bucket. |
| <a name="output_endpoint"></a> [endpoint](#output\_endpoint) | S3 API endpoint URL. |
| <a name="output_region"></a> [region](#output\_region) | Region of the B2 account. |
| <a name="output_secret_access_key"></a> [secret\_access\_key](#output\_secret\_access\_key) | Application key. |
<!-- END_TF_DOCS -->
