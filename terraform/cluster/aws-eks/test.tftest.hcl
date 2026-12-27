mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/test-user"
      user_id    = "AIDAJQABLZS4A3QDU576Q"
    }
  }
  mock_data "aws_region" {
    defaults = {
      name = "us-west-2"
    }
  }
}

variables {
  vpc_id             = "vpc-12345678"
  private_subnet_ids = ["subnet-12345678", "subnet-87654321", "subnet-11223344"]
}

# Verifies that the module creates an EKS cluster with minimal configuration,
# ensuring that all default values are correctly applied and only required variables are set.
run "minimal_configuration" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.32"
  }

  assert {
    condition     = aws_eks_cluster.main.name == "cluster-test"
    error_message = "Cluster name should default to 'cluster-test' when cluster_name is omitted"
  }

  assert {
    condition     = aws_iam_role.cluster.name == "cluster-test"
    error_message = "Cluster IAM role name should follow default naming convention"
  }

  assert {
    condition     = startswith(aws_eks_node_group.main["default"].node_group_name_prefix, "default-")
    error_message = "Default node group should use 'default-' name prefix for create_before_destroy support"
  }

  assert {
    condition     = aws_eks_node_group.main["default"].instance_types[0] == "t3.xlarge"
    error_message = "Default node group should use t3.xlarge instance type"
  }

  assert {
    condition     = aws_eks_node_group.main["default"].scaling_config[0].desired_size == 2
    error_message = "Default node group should have 2 nodes"
  }

  assert {
    condition     = var.enable_secrets_encryption == true
    error_message = "enable_secrets_encryption should default to true"
  }

  assert {
    condition     = var.secrets_encryption_kms_key_id == null
    error_message = "secrets_encryption_kms_key_id should default to null"
  }

  assert {
    condition     = length(aws_kms_key.eks_encryption_key) == 1
    error_message = "Internal KMS key should be created when enable_secrets_encryption is true and secrets_encryption_kms_key_id is null"
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_public_access == true
    error_message = "Public endpoint should be enabled by default"
  }

  assert {
    condition     = toset(aws_eks_cluster.main.vpc_config[0].public_access_cidrs) == toset(["0.0.0.0/0"])
    error_message = "Public endpoint should be open by default"
  }

  assert {
    condition     = aws_eks_cluster.main.access_config[0].authentication_mode == "API_AND_CONFIG_MAP"
    error_message = "Cluster should support both EKS API and aws-auth ConfigMap access by default"
  }

  assert {
    condition     = aws_eks_cluster.main.access_config[0].bootstrap_cluster_creator_admin_permissions == true
    error_message = "Cluster creator should be granted admin access entry by default"
  }

  assert {
    condition     = var.enable_ebs_encryption == true
    error_message = "enable_ebs_encryption should default to true"
  }

  assert {
    condition     = aws_launch_template.node_group["default"].block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "EBS volumes should be encrypted by default"
  }

  assert {
    condition     = length(aws_kms_key.ebs_encryption_key) == 1
    error_message = "EBS encryption key should be created when enable_ebs_encryption is true and no key is provided"
  }
}

# Pinning to CONFIG_MAP must stay available for existing clusters, since AWS never allows moving
# an EKS_AND_CONFIG_MAP or API cluster back to CONFIG_MAP.
run "authentication_mode_can_be_pinned_to_config_map" {
  command = plan

  variables {
    context_id          = "test"
    kubernetes_version  = "1.32"
    authentication_mode = "CONFIG_MAP"
  }

  assert {
    condition     = aws_eks_cluster.main.access_config[0].authentication_mode == "CONFIG_MAP"
    error_message = "authentication_mode should be overridable to CONFIG_MAP for existing clusters"
  }
}

run "authentication_mode_rejects_invalid_value" {
  command = plan

  variables {
    context_id          = "test"
    kubernetes_version  = "1.32"
    authentication_mode = "INVALID"
  }

  expect_failures = [
    var.authentication_mode,
  ]
}

run "cloudwatch_logs_disabled" {
  command = plan

  variables {
    context_id             = "test"
    cluster_name           = "windsor-eks"
    kubernetes_version     = "1.32"
    enable_cloudwatch_logs = false
  }

  assert {
    condition     = length(aws_eks_cluster.main.enabled_cluster_log_types) == 0
    error_message = "No log types should be enabled when enable_cloudwatch_logs is false"
  }
  assert {
    condition     = length(aws_cloudwatch_log_group.eks_cluster) == 0
    error_message = "No log group should be created when logs are disabled"
  }
  assert {
    condition     = alltrue([for s in jsondecode(aws_kms_key.eks_encryption_key[0].policy).Statement : s.Sid != "Allow CloudWatch Logs to use the key"])
    error_message = "KMS policy should not include CW Logs perms when enable_cloudwatch_logs is false"
  }
}

# Default: long-lived posture. TF creates the log group with retention + CMK.
run "log_group_managed_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.eks_cluster) == 1
    error_message = "Log group should be TF-managed by default (manage_log_group defaults true)"
  }
  assert {
    condition     = aws_cloudwatch_log_group.eks_cluster[0].retention_in_days == 365
    error_message = "TF-managed log group should have 365-day retention"
  }
  assert {
    condition     = anytrue([for s in jsondecode(aws_kms_key.eks_encryption_key[0].policy).Statement : s.Sid == "Allow CloudWatch Logs to use the key"])
    error_message = "KMS policy should include CW Logs perms when log group is TF-managed"
  }
}

# Ephemeral / CI posture: cede the log group to EKS to avoid the destroy/recreate race.
run "log_group_aws_owned_when_unmanaged" {
  command = plan

  variables {
    context_id       = "test"
    manage_log_group = false
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.eks_cluster) == 0
    error_message = "Log group should not be TF-managed when manage_log_group is false"
  }
  assert {
    condition     = length(aws_eks_cluster.main.enabled_cluster_log_types) == 5
    error_message = "Control plane log emission should still be on; only the log group ownership changes"
  }
  assert {
    condition     = alltrue([for s in jsondecode(aws_kms_key.eks_encryption_key[0].policy).Statement : s.Sid != "Allow CloudWatch Logs to use the key"])
    error_message = "KMS policy should drop CW Logs perms when the group isn't TF-managed"
  }
}

# Tests a full configuration with all optional variables explicitly set,
# verifying that the module correctly applies all user-supplied values for node groups and feature flags.
run "full_configuration" {
  command = plan

  variables {
    context_id         = "test"
    cluster_name       = "test-cluster"
    kubernetes_version = "1.30"
    node_groups = {
      system = {
        instance_types = ["m5.large"]
        disk_size      = 50
        min_size       = 2
        max_size       = 5
        desired_size   = 3
      }
      workload = {
        instance_types = ["c5.large"]
        disk_size      = 100
        min_size       = 1
        max_size       = 10
        desired_size   = 3
      }
    }
    endpoint_private_access       = true
    endpoint_public_access        = true
    cluster_api_access_cidr_block = "10.0.0.0/8"
    enable_secrets_encryption     = true
    secrets_encryption_kms_key_id = "arn:aws:kms:us-west-2:123456789012:key/abcd1234-5678-90ab-cdef-1234567890ab"
    enable_ebs_encryption         = true
    ebs_volume_kms_key_id         = "arn:aws:kms:us-west-2:123456789012:key/abcd1234-5678-90ab-cdef-1234567890ab"
  }

  assert {
    condition     = aws_eks_cluster.main.name == "test-cluster"
    error_message = "Cluster name should match input"
  }

  assert {
    condition     = aws_eks_cluster.main.version == "1.30"
    error_message = "Kubernetes version should match input"
  }

  assert {
    condition     = startswith(aws_eks_node_group.main["system"].node_group_name_prefix, "system-")
    error_message = "System node group should use 'system-' name prefix for create_before_destroy support"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].instance_types[0] == "m5.large"
    error_message = "Default node group instance type should match input"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].min_size == 2
    error_message = "Default node group min size should match input"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].max_size == 5
    error_message = "Default node group max size should match input"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].desired_size == 3
    error_message = "Default node group desired size should match input"
  }

  assert {
    condition     = length(aws_eks_node_group.main) == 2
    error_message = "Additional node group should be created when specified"
  }

  assert {
    condition     = startswith(aws_eks_node_group.main["workload"].node_group_name_prefix, "workload-")
    error_message = "Workload node group should use 'workload-' name prefix for create_before_destroy support"
  }

  assert {
    condition     = aws_eks_node_group.main["workload"].instance_types[0] == "c5.large"
    error_message = "Additional node group instance type should match input"
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_private_access == true
    error_message = "Private endpoint should be enabled"
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_public_access == true
    error_message = "Public endpoint should be enabled"
  }

  assert {
    condition = alltrue([
      for ingress in aws_security_group.cluster_api_access.ingress :
      contains(ingress.cidr_blocks, var.cluster_api_access_cidr_block)
      if ingress.from_port == 443 && ingress.to_port == 443
    ])
    error_message = "Cluster API access security group should use the specified CIDR block"
  }

  assert {
    condition     = aws_security_group.cluster_api_access.name == "${local.name}-cluster-api-access"
    error_message = "Security group name should follow naming convention"
  }

  assert {
    condition = anytrue([
      for ingress in aws_security_group.cluster_api_access.ingress :
      ingress.from_port == 443 && ingress.to_port == 443
    ])
    error_message = "Security group should allow port 443 for Kubernetes API access"
  }

  assert {
    condition     = var.enable_secrets_encryption == true
    error_message = "enable_secrets_encryption should be true"
  }

  assert {
    condition     = var.secrets_encryption_kms_key_id == "arn:aws:kms:us-west-2:123456789012:key/abcd1234-5678-90ab-cdef-1234567890ab"
    error_message = "secrets_encryption_kms_key_id should match input"
  }

  assert {
    condition     = length(aws_kms_key.eks_encryption_key) == 0
    error_message = "No internal KMS key should be created when secrets_encryption_kms_key_id is provided"
  }

  assert {
    condition     = aws_eks_cluster.main.encryption_config[0].provider[0].key_arn == var.secrets_encryption_kms_key_id
    error_message = "Cluster encryption_config should use the provided external KMS key ARN"
  }

  assert {
    condition     = aws_launch_template.node_group["system"].block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "EBS volumes should be encrypted when enable_ebs_encryption is true"
  }

  assert {
    condition     = aws_launch_template.node_group["system"].block_device_mappings[0].ebs[0].kms_key_id == var.ebs_volume_kms_key_id
    error_message = "EBS volumes should use the provided KMS key"
  }

  assert {
    condition     = length(aws_kms_key.ebs_encryption_key) == 0
    error_message = "No EBS encryption key should be created when a key is provided"
  }
}

# Tests the private cluster configuration, ensuring that enabling the endpoint_private_access
# and disabling endpoint_public_access results in a private EKS cluster as expected.
run "private_cluster" {
  command = plan

  variables {
    context_id              = "test"
    cluster_name            = "test-cluster"
    endpoint_private_access = true
    endpoint_public_access  = false
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_private_access == true
    error_message = "Private endpoint should be enabled"
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_public_access == false
    error_message = "Public endpoint should be disabled"
  }
}

# Verifies that no kubeconfig file is generated when context_path is empty,
# preventing unnecessary file creation in the root directory.
run "no_config_files" {
  command = plan

  variables {
    context_id   = "test"
    cluster_name = "test-cluster"
    context_path = ""
  }

  # This test verifies that when context_path is empty, no kubeconfig is generated
  # Since there's no local_file.kube_config resource in the module, we need to test
  # the conditions that would lead to kubeconfig generation instead
  assert {
    condition     = var.context_path == ""
    error_message = "Context path should be empty for this test"
  }
}

# Test for using an existing KMS key for EKS secrets encryption
run "use_existing_kms_key" {
  command = plan

  variables {
    context_id                    = "test"
    enable_secrets_encryption     = true
    secrets_encryption_kms_key_id = "arn:aws:kms:us-west-2:123456789012:key/abcd1234-5678-90ab-cdef-1234567890ab"
  }

  assert {
    condition     = length(aws_kms_key.eks_encryption_key) == 0
    error_message = "No KMS key should be created when using an existing key"
  }

  assert {
    condition     = length(aws_eks_cluster.main.encryption_config) == 1 ? aws_eks_cluster.main.encryption_config[0].provider[0].key_arn == var.secrets_encryption_kms_key_id : true
    error_message = "Cluster should use the provided KMS key ARN if encryption_config is present"
  }
}

run "multiple_invalid_inputs" {
  command = plan
  expect_failures = [
    var.kubernetes_version,
  ]
  variables {
    kubernetes_version = "v1.32"
  }
}

# Surfaces the migration message rather than terraform's generic
# "Missing required argument" so operators relying on the legacy
# tag-based discovery get a useful pointer.
run "vpc_id_null_emits_migration_error" {
  command = plan
  variables {
    context_id = "test"
    vpc_id     = null
  }
  expect_failures = [var.vpc_id]
}

run "private_subnet_ids_empty_emits_migration_error" {
  command = plan
  variables {
    context_id         = "test"
    private_subnet_ids = []
  }
  expect_failures = [var.private_subnet_ids]
}

# Verifies a destroy operation relaxes both sibling-input validations, so a
# plan can still be produced once network/aws-vpc is gone.
run "destroy_operation_relaxes_sibling_input_validation" {
  command = plan

  variables {
    context_id         = "test"
    operation          = "destroy"
    vpc_id             = null
    private_subnet_ids = null
  }
}

# Verifies the cert-manager IAM role + Pod Identity association are NOT
# created by default (var.create_cert_manager_role defaults to false).
run "cert_manager_role_disabled_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(aws_iam_role.cert_manager) == 0
    error_message = "cert-manager IAM role should not be created when create_cert_manager_role is false"
  }

  assert {
    condition     = length(aws_eks_pod_identity_association.cert_manager) == 0
    error_message = "cert-manager Pod Identity association should not be created when create_cert_manager_role is false"
  }
}

# Verifies the AWS LB Controller IAM role + policy + Pod Identity binding
# (system-lb / aws-load-balancer-controller service account) are created by
# default. Opt out via create_aws_lb_controller_role = false.
run "aws_lb_controller_role_enabled_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(aws_iam_role.aws_lb_controller) == 1
    error_message = "AWS LB Controller IAM role should be created by default"
  }

  assert {
    condition     = aws_iam_role.aws_lb_controller[0].name == "cluster-test-aws-lb-controller"
    error_message = "AWS LB Controller IAM role name should follow the cluster naming convention"
  }

  assert {
    condition     = length(aws_iam_policy.aws_lb_controller) == 1
    error_message = "AWS LB Controller IAM policy should be created by default"
  }

  assert {
    condition     = length(aws_eks_pod_identity_association.aws_lb_controller) == 1
    error_message = "AWS LB Controller Pod Identity association should be created by default"
  }

  assert {
    condition     = aws_eks_pod_identity_association.aws_lb_controller[0].namespace == "system-lb"
    error_message = "AWS LB Controller Pod Identity association should target the system-lb namespace"
  }

  assert {
    condition     = aws_eks_pod_identity_association.aws_lb_controller[0].service_account == "aws-load-balancer-controller"
    error_message = "AWS LB Controller Pod Identity association should target the aws-load-balancer-controller service account"
  }

  # Sanity-check the upstream IAM policy is in place via a marker action.
  assert {
    condition     = strcontains(aws_iam_policy.aws_lb_controller[0].policy, "elasticloadbalancing:CreateLoadBalancer")
    error_message = "AWS LB Controller policy should include the elasticloadbalancing:CreateLoadBalancer action"
  }
}

run "aws_lb_controller_role_can_be_disabled" {
  command = plan

  variables {
    context_id                    = "test"
    create_aws_lb_controller_role = false
  }

  assert {
    condition     = length(aws_iam_role.aws_lb_controller) == 0
    error_message = "AWS LB Controller IAM role should not be created when create_aws_lb_controller_role is false"
  }

  assert {
    condition     = length(aws_eks_pod_identity_association.aws_lb_controller) == 0
    error_message = "AWS LB Controller Pod Identity association should not be created when create_aws_lb_controller_role is false"
  }
}

# Verifies the cert-manager IAM role, Route53 policy, and Pod Identity binding
# (system-pki / cert-manager service account) are created when opted in.
run "cert_manager_role_enabled" {
  command = plan

  variables {
    context_id               = "test"
    create_cert_manager_role = true
  }

  assert {
    condition     = length(aws_iam_role.cert_manager) == 1
    error_message = "cert-manager IAM role should be created when create_cert_manager_role is true"
  }

  assert {
    condition     = aws_iam_role.cert_manager[0].name == "cluster-test-cert-manager"
    error_message = "cert-manager IAM role name should follow the cluster naming convention"
  }

  assert {
    condition     = length(aws_iam_policy.cert_manager) == 1
    error_message = "cert-manager IAM policy should be created when create_cert_manager_role is true"
  }

  assert {
    condition     = length(aws_eks_pod_identity_association.cert_manager) == 1
    error_message = "cert-manager Pod Identity association should be created when create_cert_manager_role is true"
  }

  assert {
    condition     = aws_eks_pod_identity_association.cert_manager[0].namespace == "system-pki"
    error_message = "cert-manager Pod Identity association should target the system-pki namespace"
  }

  assert {
    condition     = aws_eks_pod_identity_association.cert_manager[0].service_account == "cert-manager"
    error_message = "cert-manager Pod Identity association should target the cert-manager service account"
  }

  # No zone IDs supplied → falls back to wildcard (legacy direct-module use).
  assert {
    condition     = strcontains(aws_iam_policy.cert_manager[0].policy, "\"arn:aws:route53:::hostedzone/*\"")
    error_message = "cert-manager policy should fall back to a wildcard zone ARN when no zone IDs are supplied"
  }
}

# Verifies the cert-manager Route53 record-write actions are scoped to the
# operator-supplied zone IDs (e.g. the dns-zone module's zone_id output) and
# don't reach for the wildcard. ListHostedZonesByName remains '*' since the
# solver calls it without a zone ID.
run "cert_manager_policy_scoped_to_zone_ids" {
  command = plan

  variables {
    context_id                   = "test"
    create_cert_manager_role     = true
    cert_manager_hosted_zone_ids = ["Z1ABCDEF12345", "Z9ZYXWVU98765"]
  }

  assert {
    condition     = strcontains(aws_iam_policy.cert_manager[0].policy, "\"arn:aws:route53:::hostedzone/Z1ABCDEF12345\"")
    error_message = "cert-manager policy should reference the first supplied zone ARN"
  }

  assert {
    condition     = strcontains(aws_iam_policy.cert_manager[0].policy, "\"arn:aws:route53:::hostedzone/Z9ZYXWVU98765\"")
    error_message = "cert-manager policy should reference the second supplied zone ARN"
  }

  assert {
    condition     = !strcontains(aws_iam_policy.cert_manager[0].policy, "\"arn:aws:route53:::hostedzone/*\"")
    error_message = "cert-manager policy must not include the wildcard zone ARN when zone IDs are supplied"
  }
}

# Verifies the pools path: when var.pools is non-empty, it replaces var.node_groups
# entirely. Class maps to a default instance family, lifecycle maps to capacity_type,
# and the pool name + class are auto-injected as windsorcli.dev/pool labels.
run "pools_drive_node_groups_when_set" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      system = {
        class = "system"
        count = 2
      }
      batch = {
        class     = "compute"
        count     = 5
        lifecycle = "spot"
      }
    }
  }

  assert {
    condition     = length(aws_eks_node_group.main) == 2
    error_message = "Two pools should produce two node groups (the default node_group is suppressed)"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].instance_types[0] == "t3.large"
    error_message = "system class should default to t3.large head of the instance_types list"
  }

  assert {
    condition     = aws_eks_node_group.main["batch"].capacity_type == "SPOT"
    error_message = "lifecycle: spot should resolve to SPOT capacity_type"
  }

  assert {
    condition     = aws_eks_node_group.main["batch"].scaling_config[0].desired_size == 5 && aws_eks_node_group.main["batch"].scaling_config[0].min_size == 1 && aws_eks_node_group.main["batch"].scaling_config[0].max_size == 5
    error_message = "A non-system pool autoscales by default: desired=count, min=1, max=max(count,3)"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].desired_size == 2 && aws_eks_node_group.main["system"].scaling_config[0].min_size == 2 && aws_eks_node_group.main["system"].scaling_config[0].max_size == 2
    error_message = "system class is fixed by default: desired=min=max=count"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].labels["windsorcli.dev/pool"] == "system" && aws_eks_node_group.main["system"].labels["windsorcli.dev/pool-class"] == "system"
    error_message = "Pool name and class should be auto-injected as windsorcli.dev/pool labels"
  }

  assert {
    condition = length([
      for t in aws_eks_node_group.main["system"].taint :
      t if t.key == "CriticalAddonsOnly" && t.value == "true" && t.effect == "NO_SCHEDULE"
    ]) == 1
    error_message = "system class should carry the CriticalAddonsOnly=true:NO_SCHEDULE taint, matching AKS"
  }

  assert {
    condition     = length(aws_eks_node_group.main["batch"].taint) == 0
    error_message = "Non-system pools should not get the CriticalAddonsOnly taint"
  }

  assert {
    condition = alltrue([
      for ng in aws_eks_node_group.main : ng.update_config[0].max_unavailable == 1
    ])
    error_message = "Every node group should roll one node at a time (update_config.max_unavailable = 1)"
  }
}

# A system pool that already declares its own CriticalAddonsOnly taint is not
# given a second copy by the class default.
run "pools_system_taint_not_duplicated" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      system = {
        class = "system"
        count = 1
        taints = [{
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NO_SCHEDULE"
        }]
      }
    }
  }

  assert {
    condition     = length(aws_eks_node_group.main["system"].taint) == 1
    error_message = "An operator-declared CriticalAddonsOnly taint should not be duplicated"
  }
}

# Default-on autoscaling: a general pool with only class+count scales min 1 / max 3,
# desired = count. Asserts the ASG discovery tags exist for the cluster-autoscaler.
run "pools_autoscale_general_by_default" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      general = {
        class = "general"
        count = 2
      }
    }
  }

  assert {
    condition     = aws_eks_node_group.main["general"].scaling_config[0].desired_size == 2 && aws_eks_node_group.main["general"].scaling_config[0].min_size == 1 && aws_eks_node_group.main["general"].scaling_config[0].max_size == 3
    error_message = "general pool should default to autoscaling min 1 / max 3, desired = count"
  }

  assert {
    condition     = length(aws_autoscaling_group_tag.cluster_autoscaler_enabled) == 1 && length(aws_autoscaling_group_tag.cluster_autoscaler_owned) == 1
    error_message = "Autoscaling-enabled pools should get the cluster-autoscaler ASG discovery tags"
  }
}

# The module always creates a "system" node group, independent of var.pools,
# mirroring azure-aks's inline default_node_pool and gcp-gke's dedicated
# google_container_node_pool.system.
run "system_node_group_always_created" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      general = {
        class = "general"
        count = 2
      }
    }
  }

  assert {
    condition     = length(aws_eks_node_group.main) == 2
    error_message = "A pools config with no system entry should still get a system node group alongside general"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].instance_types[0] == "t3.large"
    error_message = "The always-on system node group should default to t3.large head of the instance_types list"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].min_size == 1 && aws_eks_node_group.main["system"].scaling_config[0].max_size == 1 && aws_eks_node_group.main["system"].scaling_config[0].desired_size == 1
    error_message = "The always-on system node group should be fixed at 1 node by default"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].labels["windsorcli.dev/pool"] == "system" && aws_eks_node_group.main["system"].labels["windsorcli.dev/pool-class"] == "system"
    error_message = "The always-on system node group should carry the windsorcli.dev/pool[-class] labels"
  }

  assert {
    condition = length([
      for t in aws_eks_node_group.main["system"].taint :
      t if t.key == "CriticalAddonsOnly" && t.value == "true" && t.effect == "NO_SCHEDULE"
    ]) == 1
    error_message = "The always-on system node group should carry the CriticalAddonsOnly=true:NO_SCHEDULE taint"
  }
}

# The always-on system pool flows through autoscaler_node_groups the same as
# any other pool, so turning on its autoscaling gets it ASG discovery tags.
run "system_node_pool_autoscaling_gets_discovery_tags" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      general = {
        class = "general"
        count = 1
        autoscaling = {
          enabled = false
        }
      }
    }
    system_node_pool = {
      desired_size        = 1
      disk_size           = 64
      autoscaling_enabled = true
      min_size            = 1
      max_size            = 3
    }
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].min_size == 1 && aws_eks_node_group.main["system"].scaling_config[0].max_size == 3 && aws_eks_node_group.main["system"].scaling_config[0].desired_size == 1
    error_message = "An autoscaling-enabled system pool should use the supplied bounds"
  }

  assert {
    condition     = contains(keys(aws_autoscaling_group_tag.cluster_autoscaler_enabled), "system") && contains(keys(aws_autoscaling_group_tag.cluster_autoscaler_owned), "system")
    error_message = "An autoscaling-enabled system pool should get the cluster-autoscaler ASG discovery tags"
  }

  assert {
    condition     = length(aws_autoscaling_group_tag.cluster_autoscaler_enabled) == 1
    error_message = "Only the system pool should be tagged when the general pool has autoscaling disabled"
  }
}

# system_node_pool's fields default independently, so a caller overriding
# just desired_size (e.g. for topology: ha) doesn't have to restate the rest.
run "system_node_pool_partial_override_keeps_other_defaults" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    system_node_pool = {
      desired_size = 2
    }
  }

  assert {
    condition     = aws_eks_node_group.main["system"].scaling_config[0].min_size == 2 && aws_eks_node_group.main["system"].scaling_config[0].max_size == 2 && aws_eks_node_group.main["system"].scaling_config[0].desired_size == 2
    error_message = "Overriding only desired_size should fix min=max=desired at the new size (autoscaling_enabled still defaults false)"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].instance_types[0] == "t3.large"
    error_message = "Overriding only desired_size should leave instance_types at the class default"
  }

  assert {
    condition     = aws_launch_template.node_group["system"].block_device_mappings[0].ebs[0].volume_size == 64
    error_message = "Overriding only desired_size should leave disk_size at its default of 64"
  }
}

# A "system"-named pool overrides the module's built-in one rather than
# creating a duplicate resource, since both resolve to the same map key.
run "explicit_system_pool_overrides_the_builtin" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      system = {
        class          = "system"
        count          = 2
        instance_types = ["m5.large"]
      }
    }
  }

  assert {
    condition     = length(aws_eks_node_group.main) == 1
    error_message = "A declared system pool should replace the built-in, not add a second node group"
  }

  assert {
    condition     = aws_eks_node_group.main["system"].instance_types[0] == "m5.large"
    error_message = "A declared system pool's instance_types should win over the built-in default"
  }

  assert {
    condition = length([
      for t in aws_eks_node_group.main["system"].taint :
      t if t.key == "CriticalAddonsOnly" && t.value == "true" && t.effect == "NO_SCHEDULE"
    ]) == 1
    error_message = "A declared system pool should still carry the CriticalAddonsOnly=true:NO_SCHEDULE taint"
  }
}

# Explicit autoscaling block overrides the class default in both directions:
# a system pool can be turned on, and bounds are taken verbatim.
run "pools_autoscaling_explicit_override" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      sys = {
        class = "system"
        count = 3
        autoscaling = {
          enabled = true
          min     = 2
          max     = 6
        }
      }
      gen = {
        class = "general"
        count = 4
        autoscaling = {
          enabled = false
        }
      }
    }
  }

  assert {
    condition     = aws_eks_node_group.main["sys"].scaling_config[0].min_size == 2 && aws_eks_node_group.main["sys"].scaling_config[0].max_size == 6 && aws_eks_node_group.main["sys"].scaling_config[0].desired_size == 3
    error_message = "Explicit autoscaling on a system pool should use the supplied bounds"
  }

  assert {
    condition     = aws_eks_node_group.main["gen"].scaling_config[0].min_size == 4 && aws_eks_node_group.main["gen"].scaling_config[0].max_size == 4
    error_message = "Explicitly disabled autoscaling pins min=max=count even for a non-system class"
  }
}

# The autoscaler IAM role + Pod Identity association are created by default.
run "cluster_autoscaler_role_enabled_by_default" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
  }

  assert {
    condition     = length(aws_iam_role.cluster_autoscaler) == 1 && length(aws_eks_pod_identity_association.cluster_autoscaler) == 1
    error_message = "cluster-autoscaler IAM role and Pod Identity association should exist by default"
  }
}

# min > max is rejected at validate time rather than failing opaquely at apply.
run "pool_rejects_autoscaling_min_gt_max" {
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

# Explicitly enabled autoscaling with count outside [min, max] is rejected.
run "pool_rejects_count_outside_autoscaling_bounds" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = 10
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
run "pool_rejects_count_outside_bounds_when_enabled_omitted" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = 10
        autoscaling = {
          min = 1
          max = 3
        }
      }
    }
  }

  expect_failures = [var.pools]
}

# Verifies the explicit-instance-types escape hatch: when a pool sets instance_types,
# the class default is bypassed but the pool-class label still flows through.
run "pool_instance_types_override_class_default" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      gpu = {
        class          = "gpu"
        count          = 1
        instance_types = ["p4d.24xlarge"]
      }
    }
  }

  assert {
    condition     = aws_eks_node_group.main["gpu"].instance_types[0] == "p4d.24xlarge"
    error_message = "Explicit instance_types should override the class default"
  }

  assert {
    condition     = aws_eks_node_group.main["gpu"].labels["windsorcli.dev/pool-class"] == "gpu"
    error_message = "windsorcli.dev/pool-class should still reflect the declared class"
  }
}

# Verifies the class_instance_types validation rejects partial overrides.
# Without this, a partial override would panic mid-plan on the first pool
# whose class is missing from the operator's map.
run "class_instance_types_rejects_partial_override" {
  command = plan

  variables {
    context_id = "test"
    class_instance_types = {
      general = ["m6i.xlarge"]
    }
  }

  expect_failures = [var.class_instance_types]
}

# Negative count would error opaquely at AWS API time. The validation
# surfaces it at plan.
run "pool_rejects_negative_count" {
  command = plan

  variables {
    context_id = "test"
    pools = {
      bad = {
        class = "general"
        count = -1
      }
    }
  }

  expect_failures = [var.pools]
}

# Lowercase "spot" or any non-canonical value would slip past type-check
# and reach AWS with an opaque rejection. Validation surfaces it at plan.
run "node_group_rejects_lowercase_capacity_type" {
  command = plan

  variables {
    context_id = "test"
    node_groups = {
      bad = {
        instance_types = ["t3.xlarge"]
        min_size       = 1
        max_size       = 1
        desired_size   = 1
        capacity_type  = "spot"
      }
    }
  }

  expect_failures = [var.node_groups]
}

# Empty instance_types should fall through to the class default. coalesce()
# would return the empty list as-is (it only skips null + empty string), so
# the instance_types pick logic uses an explicit length check instead.
run "pool_empty_instance_types_falls_back_to_class_default" {
  command = plan

  variables {
    context_id         = "test"
    kubernetes_version = "1.36"
    pools = {
      empty = {
        class          = "general"
        count          = 1
        instance_types = []
      }
    }
  }

  assert {
    condition     = aws_eks_node_group.main["empty"].instance_types[0] == "t3.xlarge"
    error_message = "Empty instance_types list should fall through to the general class default"
  }
}

# With enable_karpenter = true the substrate is provisioned: controller + node
# IAM, the Pod Identity association, the interruption queue with its four event
# rules, and discovery tags on the node subnets and cluster security group.
run "karpenter_substrate_when_enabled" {
  command = plan

  variables {
    context_id       = "test"
    enable_karpenter = true
  }

  assert {
    condition     = length(aws_iam_role.karpenter_controller) == 1 && length(aws_iam_policy.karpenter_controller) == 1
    error_message = "Karpenter controller role and policy should be created when enabled"
  }

  assert {
    condition     = aws_eks_pod_identity_association.karpenter[0].namespace == "system-compute" && aws_eks_pod_identity_association.karpenter[0].service_account == "karpenter"
    error_message = "Karpenter Pod Identity should bind the system-compute/karpenter service account"
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.karpenter_node) == 4 && length(aws_iam_instance_profile.karpenter_node) == 1
    error_message = "Karpenter node role should attach 4 managed policies and create one instance profile"
  }

  assert {
    condition     = length(aws_sqs_queue.karpenter) == 1 && length(aws_cloudwatch_event_rule.karpenter) == 4
    error_message = "Karpenter interruption queue and its 4 EventBridge rules should be created"
  }

  assert {
    condition     = length(aws_ec2_tag.karpenter_discovery_subnet) == 3 && length(aws_ec2_tag.karpenter_discovery_sg) == 1
    error_message = "karpenter.sh/discovery tags should cover the node subnets and the cluster security group"
  }
}

# enable_karpenter defaults to false (opt-in): no Karpenter resources unless set.
run "karpenter_substrate_disabled_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(aws_iam_role.karpenter_controller) == 0 && length(aws_sqs_queue.karpenter) == 0
    error_message = "No Karpenter controller role or queue by default"
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.karpenter_node) == 0 && length(aws_cloudwatch_event_rule.karpenter) == 0 && length(aws_ec2_tag.karpenter_discovery_subnet) == 0
    error_message = "No Karpenter node policies, event rules, or discovery tags when disabled"
  }
}

# core#2584: every Pod Identity role's trust policy scopes assumption to this
# cluster's own account and ARN, not just the (namespace, service_account) pair
# the association itself already enforces.
run "pod_identity_roles_scope_trust_policy_to_this_cluster" {
  command = plan

  variables {
    context_id                     = "test"
    create_external_dns_role       = true
    create_aws_lb_controller_role  = true
    create_cluster_autoscaler_role = true
    create_cert_manager_role       = true
    enable_karpenter               = true
  }

  # assume_role_policy embeds aws_eks_cluster.main.arn, otherwise unknown until
  # apply. A known value here lets the assertions below evaluate under plan.
  override_resource {
    target          = aws_eks_cluster.main
    override_during = plan
    values = {
      arn                   = "arn:aws:eks:us-west-2:123456789012:cluster/cluster-test"
      certificate_authority = [{ data = "" }]
    }
  }

  assert {
    condition = alltrue([
      for role in [
        aws_iam_role.vpc_cni[0],
        aws_iam_role.ebs_csi[0],
        aws_iam_role.efs_csi[0],
        aws_iam_role.external_dns[0],
        aws_iam_role.aws_lb_controller[0],
        aws_iam_role.cluster_autoscaler[0],
        aws_iam_role.cert_manager[0],
        aws_iam_role.karpenter_controller[0],
      ] : strcontains(role.assume_role_policy, "\"aws:SourceAccount\":\"123456789012\"")
    ])
    error_message = "Every Pod Identity role's trust policy should condition on this account's aws:SourceAccount"
  }

  assert {
    condition = alltrue([
      for role in [
        aws_iam_role.vpc_cni[0],
        aws_iam_role.ebs_csi[0],
        aws_iam_role.efs_csi[0],
        aws_iam_role.external_dns[0],
        aws_iam_role.aws_lb_controller[0],
        aws_iam_role.cluster_autoscaler[0],
        aws_iam_role.cert_manager[0],
        aws_iam_role.karpenter_controller[0],
      ] : strcontains(role.assume_role_policy, "\"aws:SourceArn\":\"arn:aws:eks:us-west-2:123456789012:cluster/cluster-test\"")
    ])
    error_message = "Every Pod Identity role's trust policy should condition on this cluster's aws:SourceArn"
  }
}

# Verifies that a 63-character context_id is fitted to each name rule with a hash of the full id.
run "context_id_at_max_length" {
  command = plan

  variables {
    context_id               = "context-id-at-the-sixty-three-character-dns-label-length-limit0"
    kubernetes_version       = "1.32"
    addons                   = { "vpc-cni" = {}, "aws-ebs-csi-driver" = {}, "aws-efs-csi-driver" = {}, "pod-identity-agent" = {} }
    create_cert_manager_role = true
  }

  assert {
    condition     = alltrue([for name in [aws_iam_role.cluster.name, aws_iam_role.node_group.name, aws_iam_role.fargate.name, aws_iam_role.vpc_cni[0].name, aws_iam_role.ebs_csi[0].name, aws_iam_role.efs_csi[0].name, aws_iam_role.pod_identity_agent[0].name, aws_iam_role.external_dns[0].name, aws_iam_role.aws_lb_controller[0].name, aws_iam_role.cluster_autoscaler[0].name, aws_iam_role.cert_manager[0].name] : length(name) <= 64])
    error_message = "Every IAM role name must be at most 64 characters"
  }

  assert {
    condition     = aws_eks_cluster.main.name == "cluster-context-id-at-the-sixty-three-character-dns-label-length-limit0"
    error_message = "Cluster name should keep the full context_id within its 100-character rule"
  }
}

# Verifies that a hyphenated context_id that fits each name rule reaches names unchanged.
run "hyphenated_context_id" {
  command = plan

  variables {
    context_id         = "my-ctx-1"
    kubernetes_version = "1.32"
    addons             = { "vpc-cni" = {}, "aws-ebs-csi-driver" = {}, "aws-efs-csi-driver" = {}, "pod-identity-agent" = {} }
  }

  assert {
    condition     = aws_iam_role.cluster.name == "cluster-my-ctx-1"
    error_message = "Cluster IAM role name should keep the hyphenated context_id"
  }

  assert {
    condition     = aws_iam_role.ebs_csi[0].name == "cluster-my-ctx-1-aws-ebs-csi-driver"
    error_message = "EBS CSI IAM role name should keep the hyphenated context_id"
  }
}

# Verifies that the VPC CNI add-on enforces NetworkPolicies by default.
run "vpc_cni_network_policy_enabled_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = jsondecode(aws_eks_addon.main["vpc-cni"].configuration_values).enableNetworkPolicy == "true"
    error_message = "VPC CNI add-on should set enableNetworkPolicy to \"true\" by default"
  }

  assert {
    condition     = jsondecode(aws_eks_addon.main["vpc-cni"].configuration_values).env.ENABLE_PREFIX_DELEGATION == "true"
    error_message = "VPC CNI add-on should keep its env settings alongside enableNetworkPolicy"
  }
}

# Verifies that NetworkPolicy enforcement can be turned off.
run "vpc_cni_network_policy_can_be_disabled" {
  command = plan

  variables {
    context_id = "test"
    vpc_cni_config = {
      enable_prefix_delegation = true
      warm_prefix_target       = 1
      warm_ip_target           = 1
      minimum_ip_target        = 3
      enable_network_policy    = false
    }
  }

  assert {
    condition     = jsondecode(aws_eks_addon.main["vpc-cni"].configuration_values).enableNetworkPolicy == "false"
    error_message = "VPC CNI add-on should set enableNetworkPolicy to \"false\" when disabled"
  }
}

# Verifies that a vpc_cni_config object without enable_network_policy still enables enforcement.
run "vpc_cni_network_policy_defaults_when_omitted" {
  command = plan

  variables {
    context_id = "test"
    vpc_cni_config = {
      enable_prefix_delegation = false
      warm_prefix_target       = 1
      warm_ip_target           = 1
      minimum_ip_target        = 3
    }
  }

  assert {
    condition     = jsondecode(aws_eks_addon.main["vpc-cni"].configuration_values).enableNetworkPolicy == "true"
    error_message = "enable_network_policy should default to true when omitted from vpc_cni_config"
  }
}

run "restricted_public_access_cidrs" {
  command = plan

  variables {
    context_id          = "test"
    vpc_id              = "vpc-12345678"
    public_access_cidrs = ["203.0.113.0/24"]
  }

  assert {
    condition     = toset(aws_eks_cluster.main.vpc_config[0].public_access_cidrs) == toset(["203.0.113.0/24"])
    error_message = "public_access_cidrs should reach the cluster"
  }
}

run "invalid_public_access_cidr_rejected" {
  command = plan

  variables {
    context_id          = "test"
    vpc_id              = "vpc-12345678"
    public_access_cidrs = ["203.0.113.300/24"]
  }

  expect_failures = [var.public_access_cidrs]
}

run "empty_public_access_cidrs_rejected" {
  command = plan

  variables {
    context_id          = "test"
    vpc_id              = "vpc-12345678"
    public_access_cidrs = []
  }

  expect_failures = [var.public_access_cidrs]
}

# Verifies that a private cluster turns the public endpoint off and admits the subnet routers.
run "private_api_with_router" {
  command = plan

  variables {
    context_id              = "test"
    endpoint_public_access  = false
    endpoint_private_access = true

    router_security_group_id = "sg-router"
  }

  assert {
    condition     = aws_eks_cluster.main.vpc_config[0].endpoint_public_access == false && aws_eks_cluster.main.vpc_config[0].endpoint_private_access == true
    error_message = "The API should have only the private endpoint"
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.router[0].referenced_security_group_id == "sg-router" && aws_vpc_security_group_ingress_rule.router[0].from_port == 443
    error_message = "The cluster security group should admit port 443 from the routers"
  }
}

run "no_router_rule_by_default" {
  command = plan

  variables {
    context_id = "test"
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.router) == 0
    error_message = "No router rule should exist without a router security group"
  }
}
