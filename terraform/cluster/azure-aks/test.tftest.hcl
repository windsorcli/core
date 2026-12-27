mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      object_id = "22222222-2222-2222-2222-222222222222"
    }
  }
  mock_data "azurerm_subscription" {
    defaults = {
      subscription_id = "12345678-1234-9876-4563-123456789012"
    }
  }
}

# Stand-in subnet IDs every run block feeds into var.private_subnet_ids via
# the shared `variables` block below. Three entries lets the role-assignment
# for_each fan out to >1 scope and exercises the inline default (first) and
# user (last) pools landing on different subnets.
variables {
  private_subnet_ids = [
    "/subscriptions/12345678-1234-9876-4563-123456789012/resourceGroups/example-resource-group/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/private-1-test",
    "/subscriptions/12345678-1234-9876-4563-123456789012/resourceGroups/example-resource-group/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/private-2-test",
    "/subscriptions/12345678-1234-9876-4563-123456789012/resourceGroups/example-resource-group/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/private-3-test",
  ]
}


# Verifies that the module creates an AKS cluster with minimal configuration,
# ensuring that all default values are correctly applied and only required variables are set.
run "minimal_configuration" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.name == "windsor-aks-test"
    error_message = "Cluster name should default to 'windsor-aks-test' when cluster_name is omitted"
  }

  assert {
    condition     = azurerm_resource_group.aks.name == "windsor-aks-test"
    error_message = "Resource group name should default to 'windsor-aks-test' when resource_group_name is omitted"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].name == "system"
    error_message = "Default node pool should use 'system' name"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].vm_size == "Standard_D2s_v3"
    error_message = "Default node pool should use Standard_D2s_v3 VM size"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].node_count == 1
    error_message = "Default node pool should have 1 node"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].node_labels["windsorcli.dev/pool"] == "system" && azurerm_kubernetes_cluster.main.default_node_pool[0].node_labels["windsorcli.dev/pool-class"] == "system"
    error_message = "Default node pool should carry the windsorcli.dev/pool[-class] labels, matching AWS and GCP"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.role_based_access_control_enabled == true
    error_message = "RBAC should be enabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.private_cluster_enabled == false
    error_message = "Private cluster should be disabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.azure_policy_enabled == true
    error_message = "Azure policy should be enabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.local_account_disabled == true
    error_message = "Local accounts should be disabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.identity[0].type == "SystemAssigned"
    error_message = "Cluster should use system-assigned identity by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].azure_rbac_enabled == true
    error_message = "Azure RBAC should be enabled by default"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids) == 0
    error_message = "Admin group object IDs should be empty by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges == null
    error_message = "Authorized IP ranges should be null by default (allowing all)"
  }

  assert {
    condition     = length(azurerm_role_assignment.aks_rbac_admin) == 1
    error_message = "Role assignment should be created for the deployer identity by default"
  }

  assert {
    condition     = azurerm_role_assignment.aks_rbac_admin["22222222-2222-2222-2222-222222222222"].role_definition_name == "Azure Kubernetes Service RBAC Cluster Admin"
    error_message = "Role assignment should use 'Azure Kubernetes Service RBAC Cluster Admin' role"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.oidc_issuer_enabled == true
    error_message = "OIDC issuer should be enabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.workload_identity_enabled == true
    error_message = "Workload Identity should be enabled by default"
  }

  assert {
    condition     = length(azurerm_key_vault_key.key_vault_key) == 1
    error_message = "Key Vault key should be created when disk_encryption_enabled is true and key_vault_key_id is null (default)"
  }

  assert {
    condition     = length(azurerm_disk_encryption_set.main) == 1
    error_message = "Disk encryption set should be created when disk_encryption_enabled is true (default)"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].outbound_type == "userAssignedNATGateway"
    error_message = "Default outbound type should be 'userAssignedNATGateway'"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].network_plugin_mode == "overlay"
    error_message = "Network plugin mode should be 'overlay'"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].network_data_plane == "cilium"
    error_message = "Network data plane should be 'cilium'"
  }

  assert {
    condition     = contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/read")
    error_message = "Snapshot permissions should be included when enable_volume_snapshots is true (default)"
  }

  assert {
    condition     = contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/write")
    error_message = "Snapshot write permissions should be included when enable_volume_snapshots is true (default)"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.image_cleaner_enabled == true
    error_message = "Image Cleaner should be enabled by default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.image_cleaner_interval_hours == 48
    error_message = "Image Cleaner interval should default to 48 hours"
  }

  assert {
    condition     = length(null_resource.convert_kubeconfig) == 0
    error_message = "convert_kubeconfig resource should not be created when kubelogin_mode is empty (default)"
  }

  assert {
    condition     = length(azurerm_role_assignment.subnet_network_contributor_cp) == 3
    error_message = "Network Contributor role should be assigned once per private subnet (3 in this run's input list)"
  }
}

# default_node_pool's fields default independently, so a caller overriding
# just node_count (e.g. for topology: ha) doesn't have to restate the rest.
run "default_node_pool_partial_override_keeps_other_defaults" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    default_node_pool = {
      node_count = 2
    }
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].node_count == 2
    error_message = "Overriding only node_count should take effect"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].vm_size == "Standard_D2s_v3"
    error_message = "Overriding only node_count should leave vm_size at its default"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].upgrade_settings[0].drain_timeout_in_minutes == 30
    error_message = "Overriding only node_count should leave upgrade_settings at its default rather than dropping it to null"
  }
}

# Tests a full configuration with all optional variables explicitly set,
# verifying that the module correctly applies all user-supplied values for node pools and feature flags.
run "full_configuration" {
  command = plan

  variables {
    context_id                = "test"
    name                      = "windsor-aks"
    cluster_name              = "test-cluster"
    resource_group_name       = "test-rg"
    kubernetes_version        = "1.36"
    oidc_issuer_enabled       = true
    workload_identity_enabled = true
    availability_zones        = ["1", "2", "3"]
    default_node_pool = {
      name                         = "system"
      vm_size                      = "Standard_D2s_v3"
      os_disk_type                 = "Managed"
      max_pods                     = 30
      host_encryption_enabled      = true
      min_count                    = 1
      max_count                    = 3
      node_count                   = 1
      only_critical_addons_enabled = false
    }
    role_based_access_control_enabled = true
    private_cluster_enabled           = false
    azure_policy_enabled              = true
    local_account_disabled            = false
    disk_encryption_enabled           = true
    key_vault_key_id                  = null
    outbound_type                     = "loadBalancer"
    authorized_ip_ranges              = ["10.0.0.0/8"]
    admin_object_ids                  = ["55555555-5555-5555-5555-555555555555"]
    enable_volume_snapshots           = true
    image_cleaner_enabled             = true
    image_cleaner_interval_hours      = 24
    context_path                      = "/tmp"
    kubelogin_mode                    = "azurecli"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.name == "test-cluster"
    error_message = "Cluster name should match input"
  }

  assert {
    condition     = azurerm_resource_group.aks.name == "test-rg"
    error_message = "Resource group name should match input"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].name == "system"
    error_message = "Default node pool name should match input"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].vm_size == "Standard_D2s_v3"
    error_message = "Default node pool VM size should match input"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].max_pods == 30
    error_message = "Default node pool max pods should match input"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.default_node_pool[0].host_encryption_enabled == true
    error_message = "Default node pool host encryption should be enabled"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools) == 1 && contains(keys(azurerm_kubernetes_cluster_node_pool.pools), "general")
    error_message = "Empty pools should fall back to a single general pool"
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["general"].vm_size == "Standard_D4s_v3"
    error_message = "Fallback general pool should resolve to the general-class default SKU"
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["general"].auto_scaling_enabled == true && azurerm_kubernetes_cluster_node_pool.pools["general"].min_count == 1 && azurerm_kubernetes_cluster_node_pool.pools["general"].max_count == 3
    error_message = "Fallback general pool should autoscale min 1 / max 3"
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["general"].host_encryption_enabled == true
    error_message = "Fallback general pool host encryption should be enabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.role_based_access_control_enabled == true
    error_message = "RBAC should be enabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.private_cluster_enabled == false
    error_message = "Private cluster should be disabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.azure_policy_enabled == true
    error_message = "Azure policy should be enabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.local_account_disabled == false
    error_message = "Local accounts should be disabled when explicitly set to false"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.identity[0].type == "SystemAssigned"
    error_message = "Cluster should use system-assigned identity"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.default_node_pool[0].zones) == 3 && contains(azurerm_kubernetes_cluster.main.default_node_pool[0].zones, "1") && contains(azurerm_kubernetes_cluster.main.default_node_pool[0].zones, "2") && contains(azurerm_kubernetes_cluster.main.default_node_pool[0].zones, "3")
    error_message = "Default node pool zones should follow var.availability_zones"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools["general"].zones) == 3 && contains(azurerm_kubernetes_cluster_node_pool.pools["general"].zones, "1") && contains(azurerm_kubernetes_cluster_node_pool.pools["general"].zones, "2") && contains(azurerm_kubernetes_cluster_node_pool.pools["general"].zones, "3")
    error_message = "User node pool zones should follow var.availability_zones"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].outbound_type == "loadBalancer"
    error_message = "Outbound type should match input value"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].network_plugin_mode == "overlay"
    error_message = "Network plugin mode should be 'overlay'"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].network_data_plane == "cilium"
    error_message = "Network data plane should be 'cilium'"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.oidc_issuer_enabled == true
    error_message = "OIDC issuer should be enabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.workload_identity_enabled == true
    error_message = "Workload Identity should be enabled"
  }

  assert {
    condition     = length(azurerm_key_vault_key.key_vault_key) == 1
    error_message = "Key Vault key should be created when disk_encryption_enabled is true and key_vault_key_id is null"
  }

  assert {
    condition     = length(azurerm_disk_encryption_set.main) == 1
    error_message = "Disk encryption set should be created when disk_encryption_enabled is true"
  }

  assert {
    condition     = contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/read")
    error_message = "Snapshot permissions should be included when enable_volume_snapshots is true"
  }

  assert {
    condition     = contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/write")
    error_message = "Snapshot write permissions should be included when enable_volume_snapshots is true"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges) == 1
    error_message = "Authorized IP ranges should contain 1 entry"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges, "10.0.0.0/8")
    error_message = "Authorized IP ranges should include 10.0.0.0/8"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].azure_rbac_enabled == true
    error_message = "Azure RBAC should be enabled"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids) == 1
    error_message = "Admin group object IDs should contain 1 entry"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids, "55555555-5555-5555-5555-555555555555")
    error_message = "Admin group object IDs should include the specified object ID"
  }

  assert {
    condition     = length(azurerm_role_assignment.aks_rbac_admin) == 2
    error_message = "Role assignments should be created for deployer plus 1 admin object ID (2 total)"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.image_cleaner_enabled == true
    error_message = "Image Cleaner should be enabled"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.image_cleaner_interval_hours == 24
    error_message = "Image Cleaner interval should match input value"
  }

  assert {
    condition     = length(null_resource.convert_kubeconfig) == 1
    error_message = "convert_kubeconfig resource should be created when kubelogin_mode is set"
  }

  assert {
    condition     = null_resource.convert_kubeconfig[0].triggers.login_mode == "azurecli"
    error_message = "convert_kubeconfig trigger should include login_mode set to azurecli"
  }
}

# Tests the private cluster configuration, ensuring that enabling the private_cluster_enabled
# variable results in a private AKS cluster as expected.
run "private_cluster" {
  command = plan

  variables {
    context_id              = "test"
    name                    = "windsor-aks"
    cluster_name            = "test-cluster"
    private_cluster_enabled = true
    kubernetes_version      = "1.36"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.private_cluster_enabled == true
    error_message = "Private cluster should be enabled"
  }
}

# Verifies that a kubeconfig file is generated,
# ensuring proper cluster access configuration.
run "config_file_created" {
  command = plan

  variables {
    context_id   = "test"
    name         = "windsor-aks"
    cluster_name = "test-cluster"
    context_path = "/tmp"
  }

  assert {
    condition     = length(null_resource.kubeconfig) >= 1
    error_message = "Kubeconfig file should be generated when context path is provided"
  }
}

run "os_type_selects_windows_interpreter" {
  command = plan

  variables {
    context_id   = "test"
    name         = "windsor-aks"
    cluster_name = "test-cluster"
    context_path = "/tmp"
    os_type      = "windows"
  }

  assert {
    condition     = null_resource.kubeconfig[0].triggers.os_type == "windows"
    error_message = "os_type trigger should carry the input value through to the kubeconfig provisioner"
  }
}

# Rejects any os_type outside the two values the Windsor CLI ever injects.
run "invalid_os_type_rejected" {
  command = plan
  expect_failures = [
    var.os_type,
  ]
  variables {
    context_id   = "test"
    name         = "windsor-aks"
    cluster_name = "test-cluster"
    context_path = "/tmp"
    os_type      = "plan9"
  }
}

run "network_configuration" {
  command = plan

  variables {
    context_id     = "test"
    service_cidr   = "10.0.0.0/16"
    dns_service_ip = "10.0.0.10"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].service_cidr == "10.0.0.0/16"
    error_message = "Service CIDR should match input value"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.network_profile[0].dns_service_ip == "10.0.0.10"
    error_message = "DNS service IP should match input value"
  }
}

# Tests the authorized IP ranges configuration, ensuring that setting authorized_ip_ranges
# results in the API server access profile being configured with the specified IP ranges.
run "authorized_ip_ranges" {
  command = plan

  variables {
    context_id           = "test"
    name                 = "windsor-aks"
    cluster_name         = "test-cluster"
    kubernetes_version   = "1.36"
    authorized_ip_ranges = ["10.0.0.0/8", "192.168.0.0/16"]
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges) == 2
    error_message = "Authorized IP ranges should contain 2 entries"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges, "10.0.0.0/8")
    error_message = "Authorized IP ranges should include 10.0.0.0/8"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges, "192.168.0.0/16")
    error_message = "Authorized IP ranges should include 192.168.0.0/16"
  }
}

# Tests the Azure RBAC configuration with admin object IDs, ensuring that the
# azure_active_directory_role_based_access_control block is configured correctly and
# role assignments are created for all specified admin object IDs plus the deployer.
run "azure_rbac_with_admin_object_ids" {
  command = plan

  variables {
    context_id             = "test"
    name                   = "windsor-aks"
    cluster_name           = "test-cluster"
    kubernetes_version     = "1.36"
    local_account_disabled = true
    admin_object_ids       = ["33333333-3333-3333-3333-333333333333", "44444444-4444-4444-4444-444444444444"]
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].azure_rbac_enabled == true
    error_message = "Azure RBAC should be enabled"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids) == 2
    error_message = "Admin group object IDs should contain 2 entries"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids, "33333333-3333-3333-3333-333333333333")
    error_message = "Admin group object IDs should include the first specified object ID"
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster.main.azure_active_directory_role_based_access_control[0].admin_group_object_ids, "44444444-4444-4444-4444-444444444444")
    error_message = "Admin group object IDs should include the second specified object ID"
  }

  assert {
    condition     = length(azurerm_role_assignment.aks_rbac_admin) == 3
    error_message = "Role assignments should be created for deployer plus 2 admin object IDs (3 total)"
  }

  assert {
    condition     = azurerm_role_assignment.aks_rbac_admin["22222222-2222-2222-2222-222222222222"].role_definition_name == "Azure Kubernetes Service RBAC Cluster Admin"
    error_message = "Role assignment for deployer should use 'Azure Kubernetes Service RBAC Cluster Admin' role"
  }

  assert {
    condition     = azurerm_role_assignment.aks_rbac_admin["33333333-3333-3333-3333-333333333333"].role_definition_name == "Azure Kubernetes Service RBAC Cluster Admin"
    error_message = "Role assignment for first admin should use 'Azure Kubernetes Service RBAC Cluster Admin' role"
  }

  assert {
    condition     = azurerm_role_assignment.aks_rbac_admin["44444444-4444-4444-4444-444444444444"].role_definition_name == "Azure Kubernetes Service RBAC Cluster Admin"
    error_message = "Role assignment for second admin should use 'Azure Kubernetes Service RBAC Cluster Admin' role"
  }
}

run "multiple_invalid_inputs" {
  command = plan
  expect_failures = [
    var.kubernetes_version,
    var.outbound_type,
  ]
  variables {
    context_id         = "test"
    kubernetes_version = "v1.34"
    outbound_type      = "invalid"
  }
}

# Tests that when key_vault_key_id is provided, no key is created and the provided key ID is used.
# This verifies the conditional logic that skips key creation when an external key is specified.
run "disk_encryption_with_provided_key" {
  command = plan

  variables {
    context_id              = "test"
    name                    = "windsor-aks"
    kubernetes_version      = "1.36"
    disk_encryption_enabled = true
    key_vault_key_id        = "https://test-kv.vault.azure.net/keys/test-key/abc123"
  }

  assert {
    condition     = length(azurerm_key_vault_key.key_vault_key) == 0
    error_message = "Key Vault key should not be created when key_vault_key_id is provided"
  }

  assert {
    condition     = length(azurerm_disk_encryption_set.main) == 1
    error_message = "Disk encryption set should be created when disk_encryption_enabled is true"
  }

  assert {
    condition     = azurerm_disk_encryption_set.main[0].key_vault_key_id == "https://test-kv.vault.azure.net/keys/test-key/abc123"
    error_message = "Disk encryption set should use the provided key_vault_key_id when specified"
  }
}

# Tests that the cert-manager and external-dns Workload Identity blocks are
# off by default for cert-manager and on by default for external-dns. The
# default settings mirror the AWS cluster module's defaults — clusters that
# don't ask for ACME shouldn't pay for an unused UAMI, but external-dns is
# baseline-on so any cluster can publish hostnames once a zone is wired in.
run "workload_identity_defaults" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.cert_manager) == 0
    error_message = "cert-manager UAMI must not be provisioned by default."
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.cert_manager) == 0
    error_message = "cert-manager federated credential must not be provisioned by default."
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.external_dns) == 1
    error_message = "external-dns UAMI must be provisioned by default (matches the AWS create_external_dns_role default)."
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.external_dns) == 1
    error_message = "external-dns federated credential must be provisioned by default."
  }

  assert {
    condition     = azurerm_federated_identity_credential.external_dns[0].subject == "system:serviceaccount:system-dns:external-dns"
    error_message = "Default federated credential subject must target the external-dns SA in system-dns."
  }
}

# Tests cert-manager Workload Identity provisioning end-to-end: the UAMI is
# created, the federated credential subject targets the cert-manager SA in
# system-pki, and the role assignment is scoped to each supplied zone ID.
# The fan-out via for_each over zone IDs lets the operator hand cert-manager
# multiple zones (e.g. apex + delegated subdomain) with one var.
run "cert_manager_workload_identity" {
  command = plan

  variables {
    context_id                   = "test"
    name                         = "windsor-aks"
    kubernetes_version           = "1.36"
    create_cert_manager_identity = true
    cert_manager_dns_zone_ids = [
      "/subscriptions/12345678-1234-9876-4563-123456789012/resourceGroups/rg-dns-test/providers/Microsoft.Network/dnszones/example.com",
      "/subscriptions/12345678-1234-9876-4563-123456789012/resourceGroups/rg-dns-test/providers/Microsoft.Network/dnszones/example.org"
    ]
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.cert_manager) == 1
    error_message = "cert-manager UAMI should be provisioned when create_cert_manager_identity is true."
  }

  assert {
    condition     = azurerm_user_assigned_identity.cert_manager[0].name == "windsor-aks-test-cert-manager"
    error_message = "cert-manager UAMI name should follow <cluster_name>-cert-manager."
  }

  assert {
    condition     = length(azurerm_role_assignment.cert_manager_dns) == 2
    error_message = "One DNS Zone Contributor assignment per zone ID."
  }

  assert {
    condition     = azurerm_federated_identity_credential.cert_manager[0].subject == "system:serviceaccount:system-pki:cert-manager"
    error_message = "Federated credential subject must follow system:serviceaccount:<ns>:<sa> using the cert_manager_namespace + cert_manager_service_account defaults."
  }

  assert {
    condition     = contains(azurerm_federated_identity_credential.cert_manager[0].audience, "api://AzureADTokenExchange")
    error_message = "Audience must include api://AzureADTokenExchange — Azure AD rejects the token exchange otherwise."
  }
}

# Tests external-dns can be turned off explicitly — important for clusters
# that intentionally publish DNS records via another mechanism (Azure
# Application Routing add-on, manual records, etc.).
run "external_dns_identity_disabled" {
  command = plan

  variables {
    context_id                   = "test"
    name                         = "windsor-aks"
    kubernetes_version           = "1.36"
    create_external_dns_identity = false
  }

  assert {
    condition     = length(azurerm_user_assigned_identity.external_dns) == 0
    error_message = "external-dns UAMI should not be provisioned when create_external_dns_identity is false."
  }

  assert {
    condition     = length(azurerm_role_assignment.external_dns_zones) == 0
    error_message = "external-dns public-zone role assignments should not be provisioned when create_external_dns_identity is false."
  }

  assert {
    condition     = length(azurerm_role_assignment.external_dns_private_zones) == 0
    error_message = "external-dns private-zone role assignments should not be provisioned when create_external_dns_identity is false."
  }
}

# Tests that external-dns gets the correct RBAC role per zone type:
# DNS Zone Contributor for public Azure DNS zones, Private DNS Zone
# Contributor for VNet-linked Azure Private DNS zones. The two zone types
# are different ARM resource types under different built-in roles, so a
# single one-size grant doesn't work — picking the right role from the
# resource ID's path segment is the load-bearing logic here.
run "external_dns_role_per_zone_type" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    external_dns_dns_zone_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-public/providers/Microsoft.Network/dnszones/public.example.com",
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-private/providers/Microsoft.Network/privateDnsZones/private.example.com",
    ]
  }

  assert {
    condition     = length(azurerm_role_assignment.external_dns_zones) == 1
    error_message = "Public-zone role assignment should fire for the dnszones entry."
  }

  assert {
    condition     = [for ra in azurerm_role_assignment.external_dns_zones : ra.role_definition_name][0] == "DNS Zone Contributor"
    error_message = "Public zones must use DNS Zone Contributor role."
  }

  assert {
    condition     = length(azurerm_role_assignment.external_dns_private_zones) == 1
    error_message = "Private-zone role assignment should fire for the privateDnsZones entry."
  }

  assert {
    condition     = [for ra in azurerm_role_assignment.external_dns_private_zones : ra.role_definition_name][0] == "Private DNS Zone Contributor"
    error_message = "Private zones must use Private DNS Zone Contributor role."
  }
}

# Tests the portable user-pool input (var.pools) — the same fields AWS-EKS exposes.
# Each pool resolves to an azurerm_kubernetes_cluster_node_pool with vm_size
# pulled from class_instance_types, lifecycle mapped to priority, and the
# operator's labels merged with windsorcli.dev/pool[-class] tags. Default empty
# map falls back to a single autoscaling general pool so a zero-config deploy
# still has workload capacity — the cluster's inline default node pool stays
# the system pool.
run "pools_empty_falls_back_to_general_pool" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools) == 1 && contains(keys(azurerm_kubernetes_cluster_node_pool.pools), "general")
    error_message = "Empty var.pools should fall back to a single general pool."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["general"].auto_scaling_enabled == true && azurerm_kubernetes_cluster_node_pool.pools["general"].min_count == 1 && azurerm_kubernetes_cluster_node_pool.pools["general"].max_count == 3
    error_message = "Fallback general pool should autoscale min 1 / max 3."
  }
}

run "pools_resolves_class_to_vm_size" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      app = { class = "general", count = 2 }
      cpu = { class = "compute", count = 1 }
    }
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools) == 2
    error_message = "Two user pools should be created from var.pools."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].vm_size == "Standard_D4s_v3"
    error_message = "general class should default to the first VM size in class_instance_types[general]."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["cpu"].vm_size == "Standard_F4s_v2"
    error_message = "compute class should default to the first VM size in class_instance_types[compute]."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].mode == "User"
    error_message = "Non-system pools must be created in User mode."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].host_encryption_enabled == true
    error_message = "Pools must enable host encryption (CKV_AZURE_227)."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].max_pods == 50
    error_message = "Pools must set max_pods >= 50 (CKV_AZURE_168)."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].auto_scaling_enabled == true && azurerm_kubernetes_cluster_node_pool.pools["app"].min_count == 1 && azurerm_kubernetes_cluster_node_pool.pools["app"].max_count == 3
    error_message = "A non-system pool should autoscale by default (min 1 / max 3)."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].temporary_name_for_rotation == "tmp${substr(md5("app"), 0, 9)}" && azurerm_kubernetes_cluster_node_pool.pools["cpu"].temporary_name_for_rotation == "tmp${substr(md5("cpu"), 0, 9)}"
    error_message = "Each pool should set a distinct 12-character temporary_name_for_rotation derived from its name."
  }

  assert {
    condition     = can(regex("^[a-z][a-z0-9]{0,11}$", azurerm_kubernetes_cluster_node_pool.pools["app"].temporary_name_for_rotation))
    error_message = "temporary_name_for_rotation must be a valid AKS agent pool name."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["app"].upgrade_settings[0].max_surge == "10%" && azurerm_kubernetes_cluster_node_pool.pools["app"].upgrade_settings[0].drain_timeout_in_minutes == 30 && azurerm_kubernetes_cluster_node_pool.pools["app"].upgrade_settings[0].node_soak_duration_in_minutes == 10
    error_message = "Regular pools should surge 10% with a 30 minute drain timeout and a 10 minute soak."
  }
}

# System-class pools stay fixed by default; an explicit autoscaling block
# overrides the class default in either direction.
run "pools_autoscaling_class_defaults_and_override" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      sys = { class = "system", count = 2 }
      gen = {
        class = "general"
        count = 4
        autoscaling = {
          enabled = false
        }
      }
      big = {
        class = "compute"
        count = 6
        autoscaling = {
          enabled = true
          min     = 2
          max     = 10
        }
      }
    }
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["sys"].auto_scaling_enabled == false
    error_message = "system class should be fixed (no autoscaling) by default."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["sys"].mode == "System"
    error_message = "A class: system pool should get AKS's native System mode, not just the taint."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["gen"].mode == "User" && azurerm_kubernetes_cluster_node_pool.pools["big"].mode == "User"
    error_message = "Non-system-class pools should stay in User mode."
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster_node_pool.pools["sys"].node_taints, "CriticalAddonsOnly=true:NoSchedule")
    error_message = "A class: system pool should carry the CriticalAddonsOnly=true:NoSchedule taint, matching AWS and GCP."
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools["gen"].node_taints) == 0 && length(azurerm_kubernetes_cluster_node_pool.pools["big"].node_taints) == 0
    error_message = "Non-system-class pools should not get the CriticalAddonsOnly taint."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["gen"].auto_scaling_enabled == false
    error_message = "Explicitly disabled autoscaling should pin a non-system pool to fixed count."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["big"].auto_scaling_enabled == true && azurerm_kubernetes_cluster_node_pool.pools["big"].min_count == 2 && azurerm_kubernetes_cluster_node_pool.pools["big"].max_count == 10
    error_message = "Explicit autoscaling bounds should be used verbatim."
  }
}

# A system-class pool that already declares its own CriticalAddonsOnly taint
# is not given a second copy by the class default.
run "pools_system_taint_not_duplicated" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      sys = {
        class = "system"
        count = 1
        taints = [{
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NoSchedule"
        }]
      }
    }
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools["sys"].node_taints) == 1
    error_message = "An operator-declared CriticalAddonsOnly taint should not be duplicated."
  }
}

# min > max and count-outside-bounds are rejected at validate time.
run "pools_reject_autoscaling_min_gt_max" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = 2
        autoscaling = {
          enabled = true
          min     = 5
          max     = 3
        }
      }
    }
  }

  expect_failures = [var.pools]
}

run "pools_reject_count_outside_autoscaling_bounds" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = 9
        autoscaling = {
          enabled = true
          min     = 1
          max     = 3
        }
      }
    }
  }

  expect_failures = [var.pools]
}

# enabled omitted but explicit bounds exclude count: the class default still
# autoscales this pool, so validation must reject it (not defer to apply).
run "pools_reject_count_outside_bounds_when_enabled_omitted" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = 9
        autoscaling = {
          min = 1
          max = 3
        }
      }
    }
  }

  expect_failures = [var.pools]
}

run "pools_explicit_instance_types_and_lifecycle" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      batch = {
        class          = "general"
        count          = 3
        lifecycle      = "spot"
        instance_types = ["Standard_D8s_v5"]
        root_disk_size = 128
        labels         = { "team" = "data" }
        taints = [{
          key    = "workload"
          value  = "batch"
          effect = "NoSchedule"
        }]
      }
    }
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["batch"].vm_size == "Standard_D8s_v5"
    error_message = "Explicit instance_types should override class defaults (first item wins on AKS — single SKU)."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["batch"].priority == "Spot"
    error_message = "lifecycle=spot should map to AKS priority=Spot."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["batch"].eviction_policy == "Delete"
    error_message = "Spot pools must set eviction_policy=Delete."
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.pools["batch"].upgrade_settings) == 0
    error_message = "Spot pools must omit upgrade_settings, which AKS rejects for priority=Spot."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["batch"].temporary_name_for_rotation == "tmp${substr(md5("batch"), 0, 9)}"
    error_message = "Spot pools should still set temporary_name_for_rotation."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.pools["batch"].os_disk_size_gb == 128
    error_message = "root_disk_size should flow through to os_disk_size_gb."
  }

  assert {
    condition     = lookup(azurerm_kubernetes_cluster_node_pool.pools["batch"].node_labels, "team", "") == "data"
    error_message = "Operator-supplied labels must be merged into node_labels."
  }

  assert {
    condition     = lookup(azurerm_kubernetes_cluster_node_pool.pools["batch"].node_labels, "windsorcli.dev/pool", "") == "batch"
    error_message = "windsorcli.dev/pool label must be auto-stamped with the pool name."
  }

  assert {
    condition     = lookup(azurerm_kubernetes_cluster_node_pool.pools["batch"].node_labels, "windsorcli.dev/pool-class", "") == "general"
    error_message = "windsorcli.dev/pool-class label must be auto-stamped with the pool class."
  }

  assert {
    condition     = contains(azurerm_kubernetes_cluster_node_pool.pools["batch"].node_taints, "workload=batch:NoSchedule")
    error_message = "Taints must render as AKS-format key=value:Effect strings."
  }
}

run "pools_invalid_class_rejected" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      bogus = { class = "bogus", count = 1 }
    }
  }

  expect_failures = [var.pools]
}

# AKS Linux node pool names are restricted to 1-12 lowercase alphanumeric
# characters starting with a letter. Hyphens / underscores / mixed case
# would otherwise hit the API at apply time with an opaque error.
run "pools_invalid_name_rejected" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    pools = {
      "extra-system" = { class = "system", count = 1 }
    }
  }

  expect_failures = [var.pools]
}

# Tests that when enable_volume_snapshots is false, snapshot permissions are not included in the role definition.
# This verifies the conditional logic that excludes snapshot operations when volume snapshots are disabled.
run "volume_snapshots_disabled" {
  command = plan

  variables {
    context_id              = "test"
    name                    = "windsor-aks"
    kubernetes_version      = "1.36"
    enable_volume_snapshots = false
  }

  assert {
    condition     = !contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/read")
    error_message = "Snapshot read permissions should not be included when enable_volume_snapshots is false"
  }

  assert {
    condition     = !contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/write")
    error_message = "Snapshot write permissions should not be included when enable_volume_snapshots is false"
  }

  assert {
    condition     = !contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/snapshots/delete")
    error_message = "Snapshot delete permissions should not be included when enable_volume_snapshots is false"
  }

  assert {
    condition     = contains(azurerm_role_definition.aks_kubelet_vmss_disk_manager.permissions[0].actions, "Microsoft.Compute/disks/read")
    error_message = "Core disk permissions should still be included when enable_volume_snapshots is false"
  }
}

# Verifies a destroy operation relaxes the private_subnet_ids validation and
# substitutes a placeholder subnet ID, so a plan can still be produced once
# network/azure-vnet is gone. Only a create-mode plan is exercised here:
# terraform test's plan_options.mode does not support "destroy", so whether
# the for_each key change correctly resolves against real prior state during
# an actual destroy remains unverified by this suite.
run "destroy_operation_relaxes_sibling_input_validation" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    operation          = "destroy"
    private_subnet_ids = null
  }

  assert {
    condition     = length(azurerm_role_assignment.subnet_network_contributor_cp) == 1
    error_message = "The placeholder subnet ID should fan out to exactly one role assignment"
  }
}

# Verifies a caller-supplied var.tags entry can't override the module's own
# WindsorContextID/Name values.
run "var_tags_cannot_override_windsor_context_id_or_name" {
  command = plan

  variables {
    context_id         = "test"
    name               = "windsor-aks"
    kubernetes_version = "1.36"
    tags = {
      WindsorContextID = "not-the-real-context"
      Name             = "not-the-real-name"
    }
  }

  assert {
    condition     = azurerm_resource_group.aks.tags["WindsorContextID"] == "test"
    error_message = "A caller-supplied WindsorContextID in var.tags must not override the module's own value"
  }

  assert {
    condition     = azurerm_resource_group.aks.tags["Name"] == azurerm_resource_group.aks.name
    error_message = "A caller-supplied Name in var.tags must not override the resource's own Name tag"
  }
}

# Verifies that a 63-character context_id is fitted to each name rule with a hash of the full id.
run "context_id_at_max_length" {
  command = plan

  variables {
    context_id                 = "context-id-at-the-sixty-three-character-dns-label-length-limit0"
    kubernetes_version         = "1.36"
    container_insights_enabled = true
  }

  assert {
    condition     = length("cluster-${local.context_id_fit.key_vault}-abc") <= 24
    error_message = "Key Vault name must be at most 24 characters"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.dns_prefix) <= 54
    error_message = "AKS dns_prefix must be at most 54 characters"
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.name) <= 63
    error_message = "AKS cluster name must be at most 63 characters"
  }

  assert {
    condition     = length(azurerm_log_analytics_workspace.aks_logs.name) <= 63
    error_message = "Log Analytics workspace name must be at most 63 characters"
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule_association.aks_dcr[0].name) <= 64
    error_message = "Data collection rule association name must be at most 64 characters"
  }
}

# Verifies that a hyphenated context_id that fits each name rule reaches names unchanged.
run "hyphenated_context_id" {
  command = plan

  variables {
    context_id         = "my-ctx-1"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = azurerm_kubernetes_cluster.main.name == "cluster-my-ctx-1"
    error_message = "AKS cluster name should keep the hyphenated context_id"
  }

  assert {
    condition     = local.context_id_fit.key_vault == "my-ctx-1"
    error_message = "Key Vault name should keep the hyphenated context_id"
  }
}

# Verifies that a long name leaves only the hash of a 63-character context_id in the Key Vault name.
run "context_id_at_max_length_with_long_name" {
  command = plan

  variables {
    context_id         = "context-id-at-the-sixty-three-character-dns-label-length-limit0"
    name               = "aks-prod-east"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = length("aks-prod-east-${local.context_id_fit.key_vault}-abc") <= 24
    error_message = "Key Vault name must be at most 24 characters"
  }
}

run "egress_addresses_join_authorized_ranges_and_key_vault_rules" {
  command = plan

  variables {
    context_id                  = "test"
    name                        = "windsor-aks"
    cluster_name                = "test-cluster"
    kubernetes_version          = "1.36"
    authorized_ip_ranges        = ["203.0.113.0/24"]
    egress_ip_addresses         = ["198.51.100.7"]
    network_acls_default_action = "Deny"
    network_acls_ip_rules       = ["203.0.113.0/24"]
  }

  assert {
    condition     = toset(azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges) == toset(["203.0.113.0/24", "198.51.100.7/32"])
    error_message = "Egress addresses should join the authorized ranges"
  }

  assert {
    condition     = azurerm_key_vault.key_vault.network_acls[0].default_action == "Deny" && toset(azurerm_key_vault.key_vault.network_acls[0].ip_rules) == toset(["203.0.113.0/24"])
    error_message = "Key vault should deny all but the allowed range"
  }
}

run "egress_addresses_ignored_when_open" {
  command = plan

  variables {
    context_id          = "test"
    name                = "windsor-aks"
    cluster_name        = "test-cluster"
    kubernetes_version  = "1.36"
    egress_ip_addresses = ["198.51.100.7"]
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster.main.api_server_access_profile) == 0 || azurerm_kubernetes_cluster.main.api_server_access_profile[0].authorized_ip_ranges == null
    error_message = "No ranges should be set when authorized_ip_ranges is null"
  }
}

run "invalid_authorized_ip_range_rejected" {
  command = plan

  variables {
    context_id           = "test"
    name                 = "windsor-aks"
    cluster_name         = "test-cluster"
    kubernetes_version   = "1.36"
    authorized_ip_ranges = ["203.0.113.5"]
  }

  expect_failures = [var.authorized_ip_ranges]
}

run "private_key_vault_rule_rejected" {
  command = plan

  variables {
    context_id            = "test"
    name                  = "windsor-aks"
    cluster_name          = "test-cluster"
    kubernetes_version    = "1.36"
    network_acls_ip_rules = ["10.0.0.0/8"]
  }

  expect_failures = [var.network_acls_ip_rules]
}
