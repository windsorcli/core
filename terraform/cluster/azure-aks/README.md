---
title: Azure AKS
description: Managed Kubernetes control plane on Azure.
---

Managed Kubernetes control plane on Azure. The module creates the AKS
cluster with workload identity enabled (so in-cluster ServiceAccounts
can federate to Entra apps without static credentials), key-vault-backed
disk encryption, and the supporting role assignments. Consumes private
subnet IDs from the `network/azure-vnet` outputs.

## Notes

### Prerequisites

Enable the EncryptionAtHost feature on the subscription before first apply:

```bash
az feature register --namespace Microsoft.Compute --name EncryptionAtHost
az provider register --namespace Microsoft.Compute
```

Requires a paid Azure subscription; free-tier vCPU quotas, VM sizes, and node-pool operations are too restricted.

### Upgrading: retiring the `autoscaled` node pool

The standalone `autoscaled` user pool has been folded into the portable `pools` model. When `var.pools` is empty, the module now materializes a single autoscaling `general` pool (Standard_D4s_v3, min 1 / max 3) in its place, so a zero-config deploy keeps the same workload capacity. The inline default pool is unchanged and stays the system pool.

Because AKS node pool names are immutable, this is a destroy-and-create, not an in-place rename: `terraform apply` destroys `autoscaled` and creates `general` in the same plan, and workloads on the old pool are drained and rescheduled. There is no state-move that avoids it. On a single-pool cluster, schedule the apply in a maintenance window, or pre-create a replacement via `var.pools` and migrate workloads before applying. Declaring any `cluster.pools` entry suppresses the fallback, so operators who already set `pools` are unaffected.

### Upgrading: `subnet_network_contributor_cp` for_each migration

This resource moved from a single instance to `for_each` over `var.private_subnet_ids`. Without intervention, `terraform apply` will destroy the existing assignment and recreate it as a keyed instance, briefly leaving the control plane without `Network Contributor` on the first subnet (transient LB provisioning failures are possible during that window).

For each cluster already in state, move the existing assignment before applying:

```bash
terraform state mv \
  'azurerm_role_assignment.subnet_network_contributor_cp' \
  'azurerm_role_assignment.subnet_network_contributor_cp["<first-private-subnet-id>"]'
```

The remaining for_each entries (other private subnets) are net-new assignments and do not affect the existing one.

### Upgrading: `external_dns_zones` resource-group scope

The DNS Zone Contributor role assignment for the external-dns identity is scoped to the resource group of each enumerated zone, not to the individual zones. This is required by the external-dns Azure provider, which calls `ListByResourceGroup` on every reconcile to discover zones — an action that the zone-scoped `DNS Zone Contributor` does not authorize. A zone-scoped grant would leave external-dns unable to enumerate, regardless of which zones were enumerated in `external_dns_dns_zone_ids`.

The operational consequence: external-dns can read and modify records in every DNS zone in any resource group it has been granted on, not just the zones passed in `external_dns_dns_zone_ids`. To bound this blast radius, place the zones external-dns is allowed to manage in a dedicated resource group that does not host other DNS zones.

If a cluster already has zone-scoped assignments in state from a prior version of this module (Windsor `feature/azure-parity` early commits), `terraform apply` will destroy them and create resource-group-scoped ones in the same plan. There is no operational gap — the zone-scoped grants were never functional for external-dns — but the destroy/create is noisy. To suppress the noise, remove the stale assignments from state before applying:

```bash
terraform state list | grep azurerm_role_assignment.external_dns_zones | \
  xargs -I{} terraform state rm '{}'
```

The next apply will then only show creates.

## Context id

Each name below has a rule narrower than the 63-character DNS label a `context_id` can be. When the id is longer than the limit shown, the module truncates the id and appends the first 6 hex characters of its SHA-256 hash. An id within the limit keeps the name unchanged. The first row is the narrowest rule.

| Name | Rule | Longest id kept |
| --- | --- | --- |
| Key Vault `<name>-<id>-<3 random>` | 3-24 characters | 12 with the default `name` |
| AKS `dns_prefix` `<name>-<id>`, also used for the cluster, resource group, Log Analytics workspace, and data collection rule names | 1-54 characters | 46 with the default `name` |

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | 5.16.0 |
| <a name="requirement_null"></a> [null](#requirement\_null) | 3.3.2 |
| <a name="requirement_random"></a> [random](#requirement\_random) | 3.9.1 |
| <a name="requirement_time"></a> [time](#requirement\_time) | 0.14.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_azurerm"></a> [azurerm](#provider\_azurerm) | 5.16.0 |
| <a name="provider_null"></a> [null](#provider\_null) | 3.3.2 |
| <a name="provider_random"></a> [random](#provider\_random) | 3.9.1 |
| <a name="provider_time"></a> [time](#provider\_time) | 0.14.2 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [azurerm_disk_encryption_set.main](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/disk_encryption_set) | resource |
| [azurerm_federated_identity_credential.cert_manager](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/federated_identity_credential) | resource |
| [azurerm_federated_identity_credential.external_dns](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/federated_identity_credential) | resource |
| [azurerm_key_vault.key_vault](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault) | resource |
| [azurerm_key_vault_access_policy.key_vault_access_policy](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault_access_policy) | resource |
| [azurerm_key_vault_access_policy.key_vault_access_policy_disk](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault_access_policy) | resource |
| [azurerm_key_vault_key.key_vault_key](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/key_vault_key) | resource |
| [azurerm_kubernetes_cluster.main](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/kubernetes_cluster) | resource |
| [azurerm_kubernetes_cluster_node_pool.pools](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/kubernetes_cluster_node_pool) | resource |
| [azurerm_log_analytics_workspace.aks_logs](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/log_analytics_workspace) | resource |
| [azurerm_monitor_data_collection_rule.container_insights](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/monitor_data_collection_rule) | resource |
| [azurerm_monitor_data_collection_rule_association.aks_dcr](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/monitor_data_collection_rule_association) | resource |
| [azurerm_monitor_diagnostic_setting.aks_cluster](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/monitor_diagnostic_setting) | resource |
| [azurerm_resource_group.aks](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/resource_group) | resource |
| [azurerm_role_assignment.aks_rbac_admin](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.cert_manager_dns](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.cp_disk_encryption_set_reader](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.external_dns_private_zones](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.external_dns_zones](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.kubelet_vmss_disk_manager](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.node_pool_disk_encryption_set_reader](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_assignment.subnet_network_contributor_cp](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_assignment) | resource |
| [azurerm_role_definition.aks_kubelet_vmss_disk_manager](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/role_definition) | resource |
| [azurerm_user_assigned_identity.cert_manager](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/user_assigned_identity) | resource |
| [azurerm_user_assigned_identity.external_dns](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/user_assigned_identity) | resource |
| [null_resource.convert_kubeconfig](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [null_resource.kubeconfig](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [random_string.key](https://registry.terraform.io/providers/hashicorp/random/3.9.1/docs/resources/string) | resource |
| [time_static.expiry](https://registry.terraform.io/providers/hashicorp/time/0.14.2/docs/resources/static) | resource |
| [azurerm_client_config.current](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config) | data source |
| [azurerm_subscription.current](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/subscription) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_admin_object_ids"></a> [admin\_object\_ids](#input\_admin\_object\_ids) | List of Azure AD Object IDs (User or Group) to assign 'Azure Kubernetes Service RBAC Cluster Admin' role. Required when local\_account\_disabled is true to ensure access. | `list(string)` | `[]` | no |
| <a name="input_authorized_ip_ranges"></a> [authorized\_ip\_ranges](#input\_authorized\_ip\_ranges) | IPv4 CIDRs allowed to reach the API server. The set MUST include the address that runs Terraform. If null, allows all. | `set(string)` | `null` | no |
| <a name="input_auto_scaler_profile"></a> [auto\_scaler\_profile](#input\_auto\_scaler\_profile) | Configuration for the AKS cluster's auto-scaler | <pre>object({<br/>    balance_similar_node_groups      = bool<br/>    max_graceful_termination_sec     = number<br/>    scale_down_delay_after_add       = string<br/>    scale_down_delay_after_delete    = string<br/>    scale_down_delay_after_failure   = string<br/>    scan_interval                    = string<br/>    scale_down_unneeded              = string<br/>    scale_down_unready               = string<br/>    scale_down_utilization_threshold = string<br/>  })</pre> | <pre>{<br/>  "balance_similar_node_groups": true,<br/>  "max_graceful_termination_sec": 600,<br/>  "scale_down_delay_after_add": "10m",<br/>  "scale_down_delay_after_delete": "10s",<br/>  "scale_down_delay_after_failure": "3m",<br/>  "scale_down_unneeded": "10m",<br/>  "scale_down_unready": "20m",<br/>  "scale_down_utilization_threshold": "0.5",<br/>  "scan_interval": "10s"<br/>}</pre> | no |
| <a name="input_automatic_upgrade_channel"></a> [automatic\_upgrade\_channel](#input\_automatic\_upgrade\_channel) | The automatic upgrade channel for the AKS cluster | `string` | `"stable"` | no |
| <a name="input_availability_zones"></a> [availability\_zones](#input\_availability\_zones) | Availability zones every node pool is placed in. Null places nodes without a zone constraint; a list (e.g. ["1","2","3"]) spreads them across those zones. | `list(string)` | `null` | no |
| <a name="input_azure_policy_enabled"></a> [azure\_policy\_enabled](#input\_azure\_policy\_enabled) | Whether to enable Azure Policy for the AKS cluster | `bool` | `true` | no |
| <a name="input_cert_manager_dns_zone_ids"></a> [cert\_manager\_dns\_zone\_ids](#input\_cert\_manager\_dns\_zone\_ids) | Full Azure resource IDs of DNS zones cert-manager is allowed to write ACME challenge records to. The DNS Zone Contributor role assignment is scoped to these zones — leave empty when create\_cert\_manager\_identity is false. | `list(string)` | `[]` | no |
| <a name="input_class_instance_types"></a> [class\_instance\_types](#input\_class\_instance\_types) | Default Azure VM size list per portable pool class. AKS pools accept a single SKU per pool — only the first entry is used; remaining entries document an operator preference order rather than an AKS-enforced fallback (the AWS-EKS equivalent does take a list at the API level). A pool's explicit instance\_types overrides this map. When overriding this variable, all seven class keys must be supplied — partial overrides are rejected at validate time. | `map(list(string))` | <pre>{<br/>  "arm64": [<br/>    "Standard_D2pds_v5",<br/>    "Standard_D4pds_v5",<br/>    "Standard_E4pds_v5"<br/>  ],<br/>  "compute": [<br/>    "Standard_F4s_v2",<br/>    "Standard_F8s_v2",<br/>    "Standard_F16s_v2"<br/>  ],<br/>  "general": [<br/>    "Standard_D4s_v3",<br/>    "Standard_D4as_v3",<br/>    "Standard_D8s_v3",<br/>    "Standard_D8as_v3"<br/>  ],<br/>  "gpu": [<br/>    "Standard_NC4as_T4_v3",<br/>    "Standard_NC8as_T4_v3"<br/>  ],<br/>  "memory": [<br/>    "Standard_E4s_v3",<br/>    "Standard_E4as_v3",<br/>    "Standard_E8s_v3"<br/>  ],<br/>  "storage": [<br/>    "Standard_L8s_v3",<br/>    "Standard_L16s_v3"<br/>  ],<br/>  "system": [<br/>    "Standard_D2s_v3",<br/>    "Standard_D2as_v3",<br/>    "Standard_D4s_v3",<br/>    "Standard_D4as_v3"<br/>  ]<br/>}</pre> | no |
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | Name of the AKS cluster | `string` | `null` | no |
| <a name="input_container_insights_enabled"></a> [container\_insights\_enabled](#input\_container\_insights\_enabled) | Enable Azure Monitor Container Insights for collecting container logs, Kubernetes events, and pod/node inventory. Disable for cost-sensitive dev/test environments or when using alternative monitoring solutions. | `bool` | `false` | no |
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | Context ID for the resources | `string` | `null` | no |
| <a name="input_context_path"></a> [context\_path](#input\_context\_path) | The path to the context folder, where kubeconfig is stored | `string` | `""` | no |
| <a name="input_create_cert_manager_identity"></a> [create\_cert\_manager\_identity](#input\_create\_cert\_manager\_identity) | Whether to provision a User-Assigned Managed Identity, DNS Zone Contributor role assignments, and Federated Identity Credential for cert-manager's azureDNS ACME DNS-01 solver. Enable when cert-manager will issue ACME certificates against an Azure DNS zone. | `bool` | `false` | no |
| <a name="input_create_external_dns_identity"></a> [create\_external\_dns\_identity](#input\_create\_external\_dns\_identity) | Whether to provision a User-Assigned Managed Identity, DNS Zone Contributor role assignments, and Federated Identity Credential for external-dns. Enable when external-dns will publish records to an Azure DNS zone. | `bool` | `true` | no |
| <a name="input_default_node_pool"></a> [default\_node\_pool](#input\_default\_node\_pool) | Configuration for the default node pool. Fields default independently, so a caller can override just node\_count. | <pre>object({<br/>    # D2s_v3 (2 vCPU / 8 GB) for broad availability: the Dsv5 family must be<br/>    # enabled per subscription+region and is absent from restricted offers<br/>    # (sponsored/free), where AKS create fails with "VM size not allowed".<br/>    # Dsv3 is GA in effectively every region. System pool stays small —<br/>    # only_critical_addons_enabled puts a CriticalAddonsOnly:NoSchedule taint<br/>    # on it, so user workloads avoid it; this pool only hosts cluster operators.<br/>    name                         = optional(string, "system")<br/>    vm_size                      = optional(string, "Standard_D2s_v3")<br/>    os_disk_type                 = optional(string, "Managed")<br/>    max_pods                     = optional(number, 48)<br/>    host_encryption_enabled      = optional(bool, true)<br/>    min_count                    = optional(number, 1)<br/>    max_count                    = optional(number, 3)<br/>    node_count                   = optional(number, 1)<br/>    only_critical_addons_enabled = optional(bool, true)<br/>    upgrade_settings = optional(object({<br/>      drain_timeout_in_minutes      = number<br/>      max_surge                     = string<br/>      node_soak_duration_in_minutes = number<br/>      }), {<br/>      drain_timeout_in_minutes      = 30<br/>      max_surge                     = "10%"<br/>      node_soak_duration_in_minutes = 10<br/>    })<br/>  })</pre> | `{}` | no |
| <a name="input_diagnostic_log_categories"></a> [diagnostic\_log\_categories](#input\_diagnostic\_log\_categories) | Set of log categories to send to Log Analytics. Default excludes expensive 'kube-audit' | `set(string)` | <pre>[<br/>  "kube-audit-admin",<br/>  "kube-controller-manager",<br/>  "cluster-autoscaler",<br/>  "guard",<br/>  "kube-scheduler"<br/>]</pre> | no |
| <a name="input_diagnostic_log_retention_days"></a> [diagnostic\_log\_retention\_days](#input\_diagnostic\_log\_retention\_days) | Number of days to retain diagnostic logs. If null, uses the Log Analytics Workspace default retention period. | `number` | `null` | no |
| <a name="input_disk_encryption_enabled"></a> [disk\_encryption\_enabled](#input\_disk\_encryption\_enabled) | Whether to enable disk encryption using Customer-Managed Keys (CMK) for the AKS cluster | `bool` | `true` | no |
| <a name="input_dns_service_ip"></a> [dns\_service\_ip](#input\_dns\_service\_ip) | IP address for Kubernetes DNS service | `string` | `"10.96.0.10"` | no |
| <a name="input_egress_ip_addresses"></a> [egress\_ip\_addresses](#input\_egress\_ip\_addresses) | Public IPv4 addresses the nodes egress from, added to authorized\_ip\_ranges when it is set. | `list(string)` | `[]` | no |
| <a name="input_enable_volume_snapshots"></a> [enable\_volume\_snapshots](#input\_enable\_volume\_snapshots) | Enable volume snapshot permissions for the kubelet identity. Set to false to use minimal permissions if volume snapshots are not needed. | `bool` | `true` | no |
| <a name="input_endpoint_private_access"></a> [endpoint\_private\_access](#input\_endpoint\_private\_access) | Whether to enable private access to the Kubernetes API server | `bool` | `false` | no |
| <a name="input_expiration_date"></a> [expiration\_date](#input\_expiration\_date) | The expiration date for the AKS cluster's key vault | `string` | `null` | no |
| <a name="input_external_dns_dns_zone_ids"></a> [external\_dns\_dns\_zone\_ids](#input\_external\_dns\_dns\_zone\_ids) | Full Azure resource IDs of DNS zones external-dns is allowed to manage records in. The DNS Zone Contributor role assignment is scoped to these zones — leave empty when create\_external\_dns\_identity is false. | `list(string)` | `[]` | no |
| <a name="input_image_cleaner_enabled"></a> [image\_cleaner\_enabled](#input\_image\_cleaner\_enabled) | Enable Image Cleaner for the AKS cluster | `bool` | `true` | no |
| <a name="input_image_cleaner_interval_hours"></a> [image\_cleaner\_interval\_hours](#input\_image\_cleaner\_interval\_hours) | Interval in hours for Image Cleaner to run | `number` | `48` | no |
| <a name="input_key_vault_key_id"></a> [key\_vault\_key\_id](#input\_key\_vault\_key\_id) | The ID of an existing Key Vault key to use for disk encryption. If null, a new key will be created. | `string` | `null` | no |
| <a name="input_kubelogin_mode"></a> [kubelogin\_mode](#input\_kubelogin\_mode) | Login mode for kubelogin convert-kubeconfig. If set, converts the kubeconfig to use this login mode. Valid values: devicecode, interactive, spn, ropc, msi, azurecli, azd, workloadidentity, azurepipelines. Leave empty to skip conversion and use the default devicecode mode from Azure. | `string` | `""` | no |
| <a name="input_kubernetes_version"></a> [kubernetes\_version](#input\_kubernetes\_version) | Version of Kubernetes to use | `string` | `"1.36"` | no |
| <a name="input_local_account_disabled"></a> [local\_account\_disabled](#input\_local\_account\_disabled) | Whether to disable local accounts for the AKS cluster | `bool` | `true` | no |
| <a name="input_name"></a> [name](#input\_name) | Name of the resource | `string` | `"cluster"` | no |
| <a name="input_network_acls_default_action"></a> [network\_acls\_default\_action](#input\_network\_acls\_default\_action) | The default action for the AKS cluster's network ACLs | `string` | `"Allow"` | no |
| <a name="input_network_acls_ip_rules"></a> [network\_acls\_ip\_rules](#input\_network\_acls\_ip\_rules) | Public IPv4 CIDRs allowed to reach the key vault. The list MUST include the address that runs Terraform when network\_acls\_default\_action is Deny. | `list(string)` | `[]` | no |
| <a name="input_oidc_issuer_enabled"></a> [oidc\_issuer\_enabled](#input\_oidc\_issuer\_enabled) | Enable OIDC issuer for the AKS cluster | `bool` | `true` | no |
| <a name="input_operation"></a> [operation](#input\_operation) | Windsor-supplied operation context: "apply" or "destroy". Relaxes validation on inputs wired from sibling components, whose values are irrelevant to a delete. | `string` | `"apply"` | no |
| <a name="input_os_type"></a> [os\_type](#input\_os\_type) | Host OS running Terraform. Windsor CLI >= v0.9.0 injects this as TF\_VAR\_os\_type; older CLIs leave it at the unix default | `string` | `"unix"` | no |
| <a name="input_outbound_type"></a> [outbound\_type](#input\_outbound\_type) | The outbound (egress) routing method which should be used for this Kubernetes Cluster. | `string` | `"userAssignedNATGateway"` | no |
| <a name="input_pools"></a> [pools](#input\_pools) | Portable user-pool definitions, keyed by pool name; mirrors the AWS-EKS pools input. Empty falls back to one autoscaling general pool. Autoscaling defaults on (min 1, max 3) for every class except system. A class: system entry gets AKS's native System pool mode, alongside the always-on default\_node\_pool, and a CriticalAddonsOnly=true:NoSchedule taint unless it declares one. | <pre>map(object({<br/>    class          = string<br/>    count          = number<br/>    lifecycle      = optional(string, "on-demand")<br/>    instance_types = optional(list(string))<br/>    root_disk_size = optional(number)<br/>    autoscaling = optional(object({<br/>      enabled = optional(bool)<br/>      min     = optional(number)<br/>      max     = optional(number)<br/>    }))<br/>    labels = optional(map(string), {})<br/>    taints = optional(list(object({<br/>      key    = string<br/>      value  = optional(string)<br/>      effect = string<br/>    })), [])<br/>  }))</pre> | `{}` | no |
| <a name="input_private_cluster_enabled"></a> [private\_cluster\_enabled](#input\_private\_cluster\_enabled) | Whether to enable private cluster for the AKS cluster | `bool` | `false` | no |
| <a name="input_private_subnet_ids"></a> [private\_subnet\_ids](#input\_private\_subnet\_ids) | Private subnet IDs the AKS node pools attach to. The inline default (system) pool uses the first; user pools use the last. Pipe network/azure-vnet's private\_subnet\_ids output. | `list(string)` | `null` | no |
| <a name="input_public_network_access_enabled"></a> [public\_network\_access\_enabled](#input\_public\_network\_access\_enabled) | Whether to enable public network access for the AKS cluster | `bool` | `true` | no |
| <a name="input_region"></a> [region](#input\_region) | Region for the resources | `string` | `"eastus"` | no |
| <a name="input_resource_group_name"></a> [resource\_group\_name](#input\_resource\_group\_name) | Name of the resource group | `string` | `null` | no |
| <a name="input_role_based_access_control_enabled"></a> [role\_based\_access\_control\_enabled](#input\_role\_based\_access\_control\_enabled) | Whether to enable role-based access control for the AKS cluster | `bool` | `true` | no |
| <a name="input_service_cidr"></a> [service\_cidr](#input\_service\_cidr) | CIDR block for Kubernetes services | `string` | `"10.96.0.0/16"` | no |
| <a name="input_sku_tier"></a> [sku\_tier](#input\_sku\_tier) | The SKU tier for the AKS cluster | `string` | `"Standard"` | no |
| <a name="input_soft_delete_retention_days"></a> [soft\_delete\_retention\_days](#input\_soft\_delete\_retention\_days) | The number of days to retain the AKS cluster's key vault | `number` | `7` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to apply to the resources | `map(string)` | `{}` | no |
| <a name="input_workload_autoscaler_profile"></a> [workload\_autoscaler\_profile](#input\_workload\_autoscaler\_profile) | Configuration for the AKS cluster's workload autoscaler | <pre>object({<br/>    keda_enabled                    = bool<br/>    vertical_pod_autoscaler_enabled = bool<br/>  })</pre> | <pre>{<br/>  "keda_enabled": false,<br/>  "vertical_pod_autoscaler_enabled": false<br/>}</pre> | no |
| <a name="input_workload_identity_enabled"></a> [workload\_identity\_enabled](#input\_workload\_identity\_enabled) | Enable Workload Identity for the AKS cluster | `bool` | `true` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_cert_manager_client_id"></a> [cert\_manager\_client\_id](#output\_cert\_manager\_client\_id) | Client ID of the cert-manager User-Assigned Managed Identity. Annotate the cert-manager ServiceAccount with azure.workload.identity/client-id=<this> so token exchange targets the right identity. Null when the identity isn't provisioned. |
| <a name="output_cert_manager_principal_id"></a> [cert\_manager\_principal\_id](#output\_cert\_manager\_principal\_id) | Principal (object) ID of the cert-manager UAMI — useful for ad-hoc role grants outside this module. |
| <a name="output_cluster_name"></a> [cluster\_name](#output\_cluster\_name) | Name of the AKS cluster. Consumed by kustomize substitutions (txt-owner-id, etc.). |
| <a name="output_cluster_oidc_issuer_url"></a> [cluster\_oidc\_issuer\_url](#output\_cluster\_oidc\_issuer\_url) | OIDC issuer URL of the cluster. Used to bind external Workload Identity Federation credentials to the cluster. |
| <a name="output_external_dns_client_id"></a> [external\_dns\_client\_id](#output\_external\_dns\_client\_id) | Client ID of the external-dns User-Assigned Managed Identity. Annotate the external-dns ServiceAccount with azure.workload.identity/client-id=<this> so token exchange targets the right identity. Null when the identity isn't provisioned. |
| <a name="output_external_dns_principal_id"></a> [external\_dns\_principal\_id](#output\_external\_dns\_principal\_id) | Principal (object) ID of the external-dns UAMI — useful for ad-hoc role grants outside this module. |
| <a name="output_resource_group_name"></a> [resource\_group\_name](#output\_resource\_group\_name) | Name of the resource group containing the AKS cluster. |
| <a name="output_subscription_id"></a> [subscription\_id](#output\_subscription\_id) | Subscription the cluster lives in. Required by cert-manager (azureDNS solver) and external-dns (Azure provider) when authenticating via Workload Identity. |
| <a name="output_tenant_id"></a> [tenant\_id](#output\_tenant\_id) | Azure AD tenant the cluster lives in. Required by cert-manager (azureDNS solver) and external-dns (Azure provider) when authenticating via Workload Identity. |
<!-- END_TF_DOCS -->
