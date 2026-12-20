---
title: Azure Postgres
description: Resource group, private DNS zone, NSG, and optional customer-managed key for Azure Database for PostgreSQL Flexible Server.
---

Per-context infrastructure for Azure Database for PostgreSQL Flexible Server: a
dedicated resource group, the private DNS zone Flexible Server's VNet-integrated
mode requires for name resolution, and a network security group scoping Postgres
(5432) to the cluster's own subnets.

Customer-managed encryption follows the same precedence as `database/aws-rds`: an
operator-supplied `key_vault_key_id` wins, otherwise the module creates a dedicated
Key Vault and key. An ephemeral context skips both and uses Flexible Server's
platform-managed encryption instead — unlike RDS, Flexible Server needs no
dedicated key-creation step to encrypt at rest.

## Context id

Each name below has a rule narrower than the 63-character DNS label a `context_id` can be. When the id is longer than the limit shown, the module truncates the id and appends the first 6 hex characters of its SHA-256 hash. An id within the limit keeps the name unchanged. The first row is the narrowest rule.

| Name | Rule | Longest id kept |
| --- | --- | --- |
| Key Vault `pg<id>`, hyphens removed | 3-24 characters | 22 after hyphens are removed |

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | 5.16.0 |
| <a name="requirement_time"></a> [time](#requirement\_time) | 0.14.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_azurerm"></a> [azurerm](#provider\_azurerm) | 5.16.0 |
| <a name="provider_time"></a> [time](#provider\_time) | 0.14.2 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [azurerm_key_vault.postgres](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault) | resource |
| [azurerm_key_vault_key.postgres](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault_key) | resource |
| [azurerm_network_security_group.azuredb](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/network_security_group) | resource |
| [azurerm_private_dns_zone.postgres](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/private_dns_zone) | resource |
| [azurerm_private_dns_zone_virtual_network_link.postgres](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/private_dns_zone_virtual_network_link) | resource |
| [azurerm_resource_group.postgres](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/resource_group) | resource |
| [azurerm_role_assignment.azuredb_cmk](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.key_vault_admin](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_subnet_network_security_group_association.azuredb](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/subnet_network_security_group_association) | resource |
| [azurerm_user_assigned_identity.azuredb_cmk](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/user_assigned_identity) | resource |
| [time_static.postgres_key_expiry](https://registry.terraform.io/providers/hashicorp/time/0.14.2/docs/resources/static) | resource |
| [azurerm_client_config.current](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_allowed_subnet_cidrs"></a> [allowed\_subnet\_cidrs](#input\_allowed\_subnet\_cidrs) | Subnet CIDRs allowed to reach Flexible Server on port 5432. Pipe network/azure-vnet's private\_subnet\_cidrs output (the AKS node subnets). | `list(string)` | `[]` | no |
| <a name="input_azuredb_subnet_id"></a> [azuredb\_subnet\_id](#input\_azuredb\_subnet\_id) | ID of the subnet delegated to Microsoft.DBforPostgreSQL/flexibleServers. Pipe network/azure-vnet's azuredb\_subnet\_id output. | `string` | `null` | no |
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | The windsor context id for this deployment | `string` | `""` | no |
| <a name="input_expiration_date"></a> [expiration\_date](#input\_expiration\_date) | The expiration date for the Key Vault key | `string` | `null` | no |
| <a name="input_key_id"></a> [key\_id](#input\_key\_id) | Existing Key Vault key ID (versionless) for Flexible Server storage encryption. Set to use a key you already manage instead of one this module creates. | `string` | `""` | no |
| <a name="input_manage_encryption_key"></a> [manage\_encryption\_key](#input\_manage\_encryption\_key) | Whether to create a dedicated Key Vault and key for Flexible Server storage encryption. False falls back to Flexible Server's platform-managed encryption. | `bool` | `true` | no |
| <a name="input_network_acls_default_action"></a> [network\_acls\_default\_action](#input\_network\_acls\_default\_action) | The default action for the Key Vault's network ACLs | `string` | `"Allow"` | no |
| <a name="input_operation"></a> [operation](#input\_operation) | Windsor-supplied operation context: "apply" or "destroy". Relaxes validation on inputs wired from sibling components, whose values are irrelevant to a delete. | `string` | `"apply"` | no |
| <a name="input_public_network_access_enabled"></a> [public\_network\_access\_enabled](#input\_public\_network\_access\_enabled) | Whether to enable public network access for the Key Vault | `bool` | `true` | no |
| <a name="input_region"></a> [region](#input\_region) | Azure region for the resource group and its resources | `string` | `"eastus"` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Additional tags to apply to all resources | `map(string)` | `{}` | no |
| <a name="input_vnet_id"></a> [vnet\_id](#input\_vnet\_id) | ID of the VNet to link the Flexible Server private DNS zone to. Pipe network/azure-vnet's vnet\_id output. | `string` | `null` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_azuredb_cmk_identity_id"></a> [azuredb\_cmk\_identity\_id](#output\_azuredb\_cmk\_identity\_id) | ID of the user-assigned identity Flexible Server's own identity block references to read the CMK. Null when using platform-managed encryption or a BYOK key (the operator's own identity already has access to that key). |
| <a name="output_key_id"></a> [key\_id](#output\_key\_id) | Versionless Key Vault key ID for Flexible Server storage encryption. Empty when using platform-managed encryption. |
| <a name="output_private_dns_zone_id"></a> [private\_dns\_zone\_id](#output\_private\_dns\_zone\_id) | ID of the private DNS zone Flexible Server's VNet-integrated mode resolves names against. |
| <a name="output_resource_group_id"></a> [resource\_group\_id](#output\_resource\_group\_id) | ID of the dedicated resource group, for scoping provisioning/crossplane-identity/azure's role assignment. |
| <a name="output_resource_group_name"></a> [resource\_group\_name](#output\_resource\_group\_name) | Name of the dedicated resource group every Flexible Server in this context is created in. |
<!-- END_TF_DOCS -->