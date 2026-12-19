---
title: GCP Cloud SQL
description: Private service connection, KMS key, and admin credentials for Cloud SQL.
---

Shared per-context infrastructure for Cloud SQL, not the database instance
itself — mirrors `database/aws-rds` and `database/azure-postgres`: a
Terraform-managed KMS key (BYOK-overridable), and here the Service
Networking private connection Cloud SQL's private-IP mode peers through,
the GCP equivalent of RDS's DB subnet group and Flexible Server's delegated
subnet.

Also creates the `system-database` namespace: Terraform runs before Flux,
so this module provisions its own copy rather than waiting on one.

## Context id

Each name below has a rule narrower than the 63-character DNS label a `context_id` can be. When the id is longer than the limit shown, the module truncates the id and appends the first 6 hex characters of its SHA-256 hash. An id within the limit keeps the name unchanged. The first row is the narrowest rule.

| Name | Rule | Longest id kept |
| --- | --- | --- |
| Global address, KMS key ring, and crypto key `cloudsql-<id>` | 1-63 characters | 54 |

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_google"></a> [google](#requirement\_google) | 8.8.0 |
| <a name="requirement_google-beta"></a> [google-beta](#requirement\_google-beta) | 8.12.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_google"></a> [google](#provider\_google) | 8.8.0 |
| <a name="provider_google-beta"></a> [google-beta](#provider\_google-beta) | 8.12.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [google-beta_google_project_service_identity.cloudsql](https://registry.terraform.io/providers/hashicorp/google-beta/8.12.0/docs/resources/google_project_service_identity) | resource |
| [google_compute_global_address.private_service_connection](https://registry.terraform.io/providers/hashicorp/google/8.8.0/docs/resources/compute_global_address) | resource |
| [google_kms_crypto_key.cloudsql](https://registry.terraform.io/providers/hashicorp/google/8.8.0/docs/resources/kms_crypto_key) | resource |
| [google_kms_crypto_key_iam_member.cloudsql](https://registry.terraform.io/providers/hashicorp/google/8.8.0/docs/resources/kms_crypto_key_iam_member) | resource |
| [google_kms_key_ring.cloudsql](https://registry.terraform.io/providers/hashicorp/google/8.8.0/docs/resources/kms_key_ring) | resource |
| [google_service_networking_connection.cloudsql](https://registry.terraform.io/providers/hashicorp/google/8.8.0/docs/resources/service_networking_connection) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | The windsor context id for this deployment | `string` | `""` | no |
| <a name="input_key_id"></a> [key\_id](#input\_key\_id) | Existing KMS CryptoKey resource name for Cloud SQL storage encryption. Set to use a key you already manage instead of one this module creates. | `string` | `""` | no |
| <a name="input_manage_encryption_key"></a> [manage\_encryption\_key](#input\_manage\_encryption\_key) | Whether to create a dedicated KMS key ring and key for Cloud SQL storage encryption. False falls back to Cloud SQL's platform-managed encryption. | `bool` | `true` | no |
| <a name="input_network_id"></a> [network\_id](#input\_network\_id) | ID of the VPC network Cloud SQL peers with for private IP connectivity. Pipe network/gcp-vpc's network\_id output. | `string` | `null` | no |
| <a name="input_operation"></a> [operation](#input\_operation) | Windsor-supplied operation context: "apply" or "destroy". Relaxes validation on inputs wired from sibling components, whose values are irrelevant to a delete. | `string` | `"apply"` | no |
| <a name="input_private_service_address"></a> [private\_service\_address](#input\_private\_service\_address) | Starting address of the /16 CIDR reserved for Cloud SQL's private service connection. Must not overlap any other range in the VPC. | `string` | `"172.28.0.0"` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | GCP project ID Cloud SQL is created in | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | GCP region for the KMS key ring | `string` | `"us-central1"` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_key_id"></a> [key\_id](#output\_key\_id) | KMS CryptoKey resource name for Cloud SQL storage encryption. Empty when using platform-managed encryption. |
| <a name="output_private_vpc_connection"></a> [private\_vpc\_connection](#output\_private\_vpc\_connection) | Service Networking connection Cloud SQL's private-IP mode peers through. A DatabaseInstance depends on this existing, not on any value it exposes. |
<!-- END_TF_DOCS -->
