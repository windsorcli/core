mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}

# Verifies that the module creates the Flux namespace, operator/instance Helm
# releases, and secrets with minimal configuration.
run "minimal_configuration" {
  command = plan

  variables {
    # Only required variables, all others use defaults
  }

  assert {
    condition     = kubernetes_namespace_v1.flux_system.metadata[0].name == "system-gitops"
    error_message = "Flux namespace should default to 'system-gitops'"
  }

  assert {
    condition     = helm_release.flux_operator.chart == "flux-operator"
    error_message = "Operator release should install the flux-operator chart"
  }

  assert {
    condition     = helm_release.flux_instance.chart == "flux-instance"
    error_message = "Instance release should install the flux-instance chart"
  }

  assert {
    condition     = kubernetes_secret_v1.git_auth.metadata[0].name == "flux-system"
    error_message = "Git auth secret name should default to 'flux-system'"
  }

  assert {
    condition     = kubernetes_secret_v1.git_auth.metadata[0].namespace == "system-gitops"
    error_message = "Git auth secret should be in the Flux namespace"
  }

  assert {
    condition     = kubernetes_secret_v1.webhook_token[0].metadata[0].namespace == "system-gitops"
    error_message = "Webhook token secret should be in the Flux namespace"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.cluster.networkPolicy == true
    error_message = "networkPolicy should be enabled to match the prior flux2 chart posture"
  }
}

# Tests a full configuration with all optional variables explicitly set.
run "full_configuration" {
  command = plan

  variables {
    flux_namespace        = "custom-gitops"
    flux_operator_version = "0.51.0"
    flux_instance_version = "0.52.0"
    flux_version          = "2.6.0"
    ssh_private_key       = "PRIVATEKEY" # checkov:skip=CKV_SECRET_6: Test file, secrets are not real
    ssh_public_key        = "PUBLICKEY"
    ssh_known_hosts       = "KNOWNHOSTS"
    git_auth_secret       = "custom-auth" # checkov:skip=CKV_SECRET_6: Test file, secrets are not real
    git_username          = "customuser"
    git_password          = "custompass"
    webhook_token         = "webhooktoken123" # checkov:skip=CKV_SECRET_6: Test file, secrets are not real
  }

  assert {
    condition     = kubernetes_namespace_v1.flux_system.metadata[0].name == "custom-gitops"
    error_message = "Flux namespace should match input"
  }

  assert {
    condition     = helm_release.flux_operator.version == var.flux_operator_version
    error_message = "Operator chart version should match input variable"
  }

  assert {
    condition     = helm_release.flux_instance.version == var.flux_instance_version
    error_message = "Instance chart version should match input variable"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.version == var.flux_version
    error_message = "FluxInstance distribution version should match flux_version"
  }

  assert {
    condition     = kubernetes_secret_v1.git_auth.metadata[0].name == "custom-auth"
    error_message = "Git auth secret name should match input"
  }

  assert {
    condition     = kubernetes_secret_v1.webhook_token[0].metadata[0].namespace == "custom-gitops"
    error_message = "Webhook token secret should be in the custom namespace"
  }
}

# Verifies that no secrets are created if all sensitive variables are empty (default)
run "no_secrets" {
  command = plan

  variables {
    ssh_private_key = ""
    ssh_public_key  = ""
    ssh_known_hosts = ""
    git_password    = ""
  }

  assert {
    condition     = kubernetes_secret_v1.git_auth.data_wo_revision != null
    error_message = "Git auth secret should have a write-only data revision (even if empty)"
  }

  assert {
    condition     = kubernetes_secret_v1.webhook_token[0].data_wo_revision != null
    error_message = "Webhook token secret should have a write-only data revision (even if empty)"
  }
}

# Verifies pull mode drops notification-controller from the components and omits
# the webhook-token secret.
run "pull_mode_omits_notification_controller_and_secret" {
  command = plan

  variables {
    mode = "pull"
  }

  assert {
    condition     = !contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "notification-controller")
    error_message = "notification-controller should be omitted in pull mode"
  }

  assert {
    condition     = length(kubernetes_secret_v1.webhook_token) == 0
    error_message = "webhook-token secret should not be created in pull mode"
  }

  assert {
    condition     = length(random_password.webhook_token) == 0
    error_message = "webhook-token random password should not be generated in pull mode"
  }
}

# Verifies push mode (default) includes notification-controller and the secret.
run "push_mode_enables_notification_controller_and_secret" {
  command = plan

  assert {
    condition     = contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "notification-controller")
    error_message = "notification-controller should be present in push mode (default)"
  }

  assert {
    condition     = length(kubernetes_secret_v1.webhook_token) == 1
    error_message = "webhook-token secret should be created in push mode"
  }
}

# Rejects invalid mode values.
run "invalid_mode_rejected" {
  command = plan

  variables {
    mode = "sideways"
  }

  expect_failures = [
    var.mode,
  ]
}

# Verifies that when webhook_token is unset (null default), the module generates
# a random token instead of storing an empty string in the secret.
run "webhook_token_auto_generated_when_null" {
  command = plan

  # No webhook_token override → null default → generation path

  assert {
    condition     = length(random_password.webhook_token) == 1
    error_message = "random_password.webhook_token should be created when webhook_token is null"
  }
}

# Verifies that an explicit empty string is also treated as "unset" and triggers generation.
run "webhook_token_auto_generated_when_empty" {
  command = plan

  variables {
    webhook_token = ""
  }

  assert {
    condition     = length(random_password.webhook_token) == 1
    error_message = "random_password.webhook_token should be created when webhook_token is empty"
  }
}

# Verifies that when webhook_token is supplied, no random password is generated.
run "webhook_token_supplied_skips_generation" {
  command = plan

  variables {
    webhook_token = "explicittoken" # checkov:skip=CKV_SECRET_6: Test file, secrets are not real
  }

  assert {
    condition     = length(random_password.webhook_token) == 0
    error_message = "random_password.webhook_token should not be created when webhook_token is supplied"
  }
}

# Verifies concurrency lands in the controller arg patches: source/kustomize get
# --concurrent=N, helm gets --concurrent=max(2, N-1).
run "concurrency_patches_controllers" {
  command = plan

  variables {
    concurrency = 6
  }

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if p.target.name == "source-controller" && strcontains(p.patch, "--concurrent=6")
    ]) > 0
    error_message = "source-controller should receive --concurrent=6"
  }

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if p.target.name == "helm-controller" && strcontains(p.patch, "--concurrent=5")
    ]) > 0
    error_message = "helm-controller should receive --concurrent=5 (max(2, 6-1))"
  }
}

# Verifies helm-controller records OCI chart versions without a digest suffix, which the
# helm provider cannot fetch.
run "helm_controller_disables_chart_digest_tracking" {
  command = plan

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if p.target.name == "helm-controller" && strcontains(p.patch, "--feature-gates=DisableChartDigestTracking=true")
    ]) == 1
    error_message = "helm-controller should receive --feature-gates=DisableChartDigestTracking=true"
  }
}

# Verifies every default controller gets a priorityClassName patch referencing
# the platform_critical PriorityClass.
run "priority_class_patches_all_default_controllers" {
  command = plan

  assert {
    condition     = kubernetes_priority_class_v1.platform_critical.metadata[0].name == "windsorcli-platform-critical"
    error_message = "platform_critical PriorityClass should be named windsorcli-platform-critical"
  }

  assert {
    condition = alltrue([
      for name in ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "windsorcli-platform-critical")
      ]) > 0
    ])
    error_message = "every default controller (source/kustomize/helm/notification) should receive a priorityClassName patch"
  }
}

# Verifies every default controller also gets the CriticalAddonsOnly toleration
# and a preferred nodeAffinity toward the system pool, alongside priorityClassName.
run "system_pool_patches_all_default_controllers" {
  command = plan

  assert {
    condition = alltrue([
      for name in ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "CriticalAddonsOnly")
      ]) > 0
    ])
    error_message = "every default controller should receive the CriticalAddonsOnly toleration patch"
  }

  assert {
    condition = alltrue([
      for name in ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "windsorcli.dev/pool-class")
      ]) > 0
    ])
    error_message = "every default controller should receive the system pool-class nodeAffinity patch"
  }
}

# var.replicas patches every default controller's replica count explicitly,
# on top of the always-on toleration/affinity/priorityClassName patches.
run "replicas_patches_all_default_controllers" {
  command = plan

  variables {
    replicas = 2
  }

  assert {
    condition = alltrue([
      for name in ["kustomize-controller", "helm-controller", "notification-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "\"path\": \"/spec/replicas\"") && strcontains(p.patch, "\"value\": 2")
      ]) > 0
    ])
    error_message = "var.replicas should patch every default controller's replica count except source-controller"
  }

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if p.target.name == "source-controller" && strcontains(p.patch, "\"path\": \"/spec/replicas\"") && strcontains(p.patch, "\"value\": 1")
    ]) > 0
    error_message = "source-controller should stay pinned to 1 replica regardless of var.replicas — its standby replica never reports ready under leader election"
  }
}

# Default (replicas = 1) still patches explicitly, matching the implicit
# Kubernetes default — harmless, and keeps the mechanism uniform.
run "replicas_defaults_to_one" {
  command = plan

  assert {
    condition = alltrue([
      for name in ["source-controller", "kustomize-controller", "helm-controller", "notification-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "\"path\": \"/spec/replicas\"") && strcontains(p.patch, "\"value\": 1")
      ]) > 0
    ])
    error_message = "Default replicas (1) should still be patched explicitly"
  }
}

# Verifies leader_election=false appends --enable-leader-election=false to every
# controller via a patch. Default (true) is covered by the clean run below.
run "leader_election_disabled" {
  command = plan

  variables {
    leader_election  = false
    image_automation = true
    image_reflection = true
  }

  assert {
    condition = alltrue([
      for name in ["source-controller", "kustomize-controller", "helm-controller", "notification-controller", "image-automation-controller", "image-reflector-controller"] :
      length([
        for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
        p if p.target.name == name && strcontains(p.patch, "--enable-leader-election=false")
      ]) > 0
    ])
    error_message = "every controller should receive --enable-leader-election=false"
  }
}

# Verifies the default (leader_election=true) emits no leader-election flag and
# no patch for controllers that only carry that flag (notification by default).
run "leader_election_default_leaves_flags_clean" {
  command = plan

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if strcontains(p.patch, "--enable-leader-election=false")
    ]) == 0
    error_message = "no controller should receive the leader-election flag by default"
  }

  assert {
    condition = length([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p if p.target.name == "notification-controller" && strcontains(p.patch, "/args/-")
    ]) == 0
    error_message = "notification-controller should have no args patch by default"
  }
}

# Verifies image-automation and image-reflector controllers are absent by default.
run "image_controllers_disabled_by_default" {
  command = plan

  assert {
    condition     = !contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "image-automation-controller")
    error_message = "image-automation-controller should be absent by default"
  }

  assert {
    condition     = !contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "image-reflector-controller")
    error_message = "image-reflector-controller should be absent by default"
  }
}

# Verifies image-automation and image-reflector controllers can be opted in.
run "image_controllers_enabled_when_requested" {
  command = plan

  variables {
    image_automation = true
    image_reflection = true
  }

  assert {
    condition     = contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "image-automation-controller")
    error_message = "image-automation-controller should be present when image_automation=true"
  }

  assert {
    condition     = contains(yamldecode(helm_release.flux_instance.values[0]).instance.components, "image-reflector-controller")
    error_message = "image-reflector-controller should be present when image_reflection=true"
  }
}

# Verifies the readiness gate waits on the FluxInstance Ready condition in the
# Flux namespace, with a Role scoped to fluxinstances.
run "readiness_gate_waits_on_fluxinstance" {
  command = plan

  assert {
    condition     = kubernetes_job_v1.flux_ready_gate.metadata[0].namespace == "system-gitops"
    error_message = "readiness gate Job should run in the Flux namespace"
  }

  assert {
    condition     = strcontains(kubernetes_job_v1.flux_ready_gate.spec[0].template[0].spec[0].container[0].command[2], "kubectl wait --for=condition=Ready --timeout=10m fluxinstance/flux")
    error_message = "readiness gate should wait on the FluxInstance Ready condition"
  }

  assert {
    condition     = contains(kubernetes_role_v1.flux_ready_gate.rule[0].resources, "fluxinstances")
    error_message = "readiness gate Role should grant access to fluxinstances"
  }
}

# Verifies the chart and image locations default to upstream.
run "upstream_locations_by_default" {
  command = plan

  assert {
    condition     = helm_release.flux_operator.repository == "oci://ghcr.io/controlplaneio-fluxcd/charts" && helm_release.flux_instance.repository == "oci://ghcr.io/controlplaneio-fluxcd/charts"
    error_message = "Both Flux charts should default to the upstream controlplaneio-fluxcd OCI repository"
  }

  assert {
    condition     = yamldecode(helm_release.flux_operator.values[0]).image.repository == "ghcr.io/controlplaneio-fluxcd/flux-operator"
    error_message = "flux-operator image should default to ghcr.io/controlplaneio-fluxcd/flux-operator"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.registry == "ghcr.io/fluxcd"
    error_message = "Flux controllers should default to ghcr.io/fluxcd"
  }

  assert {
    condition     = regex("^[^:@]+", kubernetes_job_v1.flux_ready_gate.spec[0].template[0].spec[0].container[0].image) == "ghcr.io/windsorcli/utils"
    error_message = "readiness gate should default to the pinned utils image"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.artifact == ""
    error_message = "Flux distribution artifact should default to empty, so the operator uses the manifests in its image"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.variant == ""
    error_message = "Flux distribution variant should default to empty, so the chart omits it"
  }

  assert {
    condition     = length(kubernetes_secret_v1.image_pull) == 0 && yamldecode(helm_release.flux_instance.values[0]).instance.distribution.imagePullSecret == "" && length(yamldecode(helm_release.flux_operator.values[0]).image.pullSecrets) == 0
    error_message = "No image pull Secret should exist or be referenced by default"
  }
}

# Verifies every chart and image location follows its input so a mirror
# registry can serve the whole Flux bootstrap.
run "mirror_locations" {
  command = plan

  variables {
    chart_repository          = "oci://registry.example.com/charts"
    operator_image_repository = "registry.example.com/controlplaneio-fluxcd/flux-operator"
    distribution_registry     = "registry.example.com/fluxcd"
    distribution_artifact     = "oci://registry.example.com/controlplaneio-fluxcd/flux-operator-manifests:v0.62.1"
    ready_gate_image          = "registry.example.com/windsorcli/utils:1.37.2-r1"
    distribution_variant      = "upstream-alpine"
    image_pull_secret         = "{\"auths\":{\"registry.example.com\":{\"auth\":\"dXNlcjpwYXNz\"}}}"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.variant == "upstream-alpine"
    error_message = "Flux distribution variant should follow distribution_variant"
  }

  assert {
    condition     = kubernetes_secret_v1.image_pull[0].type == "kubernetes.io/dockerconfigjson"
    error_message = "image_pull_secret should create a dockerconfigjson Secret"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.imagePullSecret == kubernetes_secret_v1.image_pull[0].metadata[0].name
    error_message = "Flux controllers should pull with the image pull Secret"
  }

  assert {
    condition     = yamldecode(helm_release.flux_operator.values[0]).image.pullSecrets == [{ name = kubernetes_secret_v1.image_pull[0].metadata[0].name }]
    error_message = "flux-operator should pull with the image pull Secret"
  }

  assert {
    condition     = helm_release.flux_operator.repository == "oci://registry.example.com/charts" && helm_release.flux_instance.repository == "oci://registry.example.com/charts"
    error_message = "Both Flux charts should be read from chart_repository"
  }

  assert {
    condition     = yamldecode(helm_release.flux_operator.values[0]).image.repository == "registry.example.com/controlplaneio-fluxcd/flux-operator"
    error_message = "flux-operator image should follow operator_image_repository"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.registry == "registry.example.com/fluxcd"
    error_message = "Flux controller registry should follow distribution_registry"
  }

  assert {
    condition     = yamldecode(helm_release.flux_operator.values[0]).image.tag == var.operator_image_tag
    error_message = "flux-operator image tag should follow operator_image_tag"
  }

  assert {
    condition = anytrue([
      for p in yamldecode(helm_release.flux_instance.values[0]).instance.kustomize.patches :
      p.target.name == "source-controller" && strcontains(p.patch, "registry.example.com/fluxcd/source-controller:${var.controller_image_tags["source-controller"]}")
    ])
    error_message = "Flux controller images should follow distribution_registry and controller_image_tags"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.artifact == "oci://registry.example.com/controlplaneio-fluxcd/flux-operator-manifests:v0.62.1"
    error_message = "Flux distribution artifact should follow distribution_artifact"
  }

  assert {
    condition     = kubernetes_job_v1.flux_ready_gate.spec[0].template[0].spec[0].container[0].image == "registry.example.com/windsorcli/utils:1.37.2-r1"
    error_message = "readiness gate image should follow ready_gate_image"
  }
}

# Verifies a null location falls back to the upstream default (facets pass null when unset).
run "null_locations_fall_back_to_defaults" {
  command = plan

  variables {
    chart_repository      = null
    distribution_registry = null
  }

  assert {
    condition     = helm_release.flux_operator.repository == "oci://ghcr.io/controlplaneio-fluxcd/charts"
    error_message = "A null chart_repository should fall back to the upstream default"
  }

  assert {
    condition     = yamldecode(helm_release.flux_instance.values[0]).instance.distribution.registry == "ghcr.io/fluxcd"
    error_message = "A null distribution_registry should fall back to the upstream default"
  }
}

# Verifies malformed chart and image locations are rejected.
run "invalid_locations_rejected" {
  command = plan

  variables {
    chart_repository          = "https://ghcr.io/controlplaneio-fluxcd/charts" # not OCI
    operator_image_repository = "ghcr.io/"                                     # trailing slash, no path
    distribution_registry     = "https://ghcr.io/fluxcd"                       # scheme
    distribution_artifact     = "ghcr.io/controlplaneio-fluxcd/manifests"      # not OCI
    ready_gate_image          = "docker://alpine/k8s"                          # scheme
    distribution_variant      = "distroless"                                   # not a variant
    image_pull_secret         = "{\"registry\":\"ghcr.io\"}"                   # no auths key
  }

  expect_failures = [
    var.chart_repository,
    var.operator_image_repository,
    var.distribution_registry,
    var.distribution_artifact,
    var.ready_gate_image,
    var.distribution_variant,
    var.image_pull_secret,
  ]
}

# Verifies version input validation rules are enforced for both version inputs.
run "multiple_invalid_inputs" {
  command = plan
  expect_failures = [
    var.flux_operator_version,
    var.flux_version,
  ]
  variables {
    flux_operator_version = "0.52" # Missing patch version
    flux_version          = "2.5"  # Missing patch version
  }
}
