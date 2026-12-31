mock_provider "helm" {}

variables {
  image_tags = {
    cilium   = "v1.2.3@sha256:aaaa"
    operator = "v1.2.3@sha256:bbbb"
    envoy    = "v4.5.6@sha256:cccc"
    certgen  = "v0.7.8@sha256:dddd"
  }
}

# Verifies the bootstrap helm_release is created with the expected metadata and
# chart-default values (privileged on, cgroup auto-mount on, no explicit caps).
run "minimal_configuration" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
  }

  assert {
    condition     = helm_release.cilium.chart == "cilium"
    error_message = "Chart should be 'cilium'"
  }

  assert {
    condition     = helm_release.cilium.name == "cilium"
    error_message = "Release name should be 'cilium' so Flux can adopt it via matching releaseName"
  }

  assert {
    condition     = helm_release.cilium.namespace == "kube-system"
    error_message = "Release should be installed in kube-system per Cilium upstream convention"
  }

  assert {
    condition     = helm_release.cilium.repository == "oci://quay.io/cilium/charts"
    error_message = "Repository should be the official Cilium OCI chart registry"
  }

  assert {
    condition     = helm_release.cilium.timeout == 600
    error_message = "Timeout should be 600s to accommodate cold-cluster image pulls + CRD apply"
  }

  assert {
    condition     = helm_release.cilium.wait == true
    error_message = "wait=true ensures downstream terraform steps don't race the bootstrap"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).ipam.mode == "kubernetes"
    error_message = "IPAM mode should default to 'kubernetes'"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.replicas == 2
    error_message = "Default topology is multi-node so operator replicas should be 2 (chart-aligned for controller redundancy)"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).kubeProxyReplacement == true
    error_message = "kubeProxyReplacement should be enabled by default"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).k8sServiceHost == "10.5.0.10"
    error_message = "k8sServiceHost should reflect the k8s_service_host input"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).k8sServicePort == 6443
    error_message = "k8sServicePort should default to 6443"
  }

  assert {
    condition     = !contains(keys(yamldecode(helm_release.cilium.values[0])), "securityContext")
    error_message = "securityContext should be absent when privileged, so the chart default applies"
  }

  assert {
    condition     = !contains(keys(yamldecode(helm_release.cilium.values[0])), "cgroup")
    error_message = "cgroup should be absent when auto-mount is on, so the chart default applies"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).encryption.ztunnel.image.digest == ""
    error_message = "ztunnel image digest should be pinned to a non-null string regardless of encryption mode"
  }

  assert {
    condition     = helm_release.cilium.take_ownership == true
    error_message = "take_ownership should be true so the bootstrap upgrade can adopt unowned resources like cilium-ca instead of erroring"
  }

  assert {
    condition     = helm_release.cilium.reuse_values == true
    error_message = "reuse_values should be true so a bootstrap re-apply merges onto Flux-owned values (hubble, gateway, l2) instead of overwriting them"
  }
}

# Verifies privileged=false swaps full-privileged mode for an explicit Linux
# capability set (required on Talos and other non-privileged-pod environments).
run "privileged_false_sets_explicit_capabilities" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    privileged       = false
  }

  assert {
    condition     = contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.ciliumAgent, "NET_ADMIN")
    error_message = "ciliumAgent capabilities should include NET_ADMIN"
  }

  assert {
    condition     = contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.ciliumAgent, "SYS_ADMIN")
    error_message = "ciliumAgent capabilities should include SYS_ADMIN"
  }

  assert {
    condition     = contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.cleanCiliumState, "NET_ADMIN")
    error_message = "cleanCiliumState capabilities should include NET_ADMIN"
  }
}

# Verifies cgroup_auto_mount=false disables the agent's self-mount and points
# at the pre-existing cgroup v2 mount at /sys/fs/cgroup.
run "cgroup_auto_mount_false_configures_host_mount" {
  command = plan

  variables {
    k8s_service_host  = "10.5.0.10"
    cgroup_auto_mount = false
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).cgroup.autoMount.enabled == false
    error_message = "cgroup.autoMount.enabled should be false"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).cgroup.hostRoot == "/sys/fs/cgroup"
    error_message = "cgroup.hostRoot should point at the standard cgroup v2 mount"
  }
}

# Verifies that disabling kube-proxy replacement omits the API server wiring
# so the chart falls back to in-cluster service discovery.
run "kube_proxy_replacement_disabled" {
  command = plan

  variables {
    kube_proxy_replacement = false
  }

  assert {
    condition     = !contains(keys(yamldecode(helm_release.cilium.values[0])), "kubeProxyReplacement")
    error_message = "kubeProxyReplacement should be absent when kube-proxy replacement is disabled"
  }

  assert {
    condition     = !contains(keys(yamldecode(helm_release.cilium.values[0])), "k8sServiceHost")
    error_message = "k8sServiceHost should be absent when kube-proxy replacement is disabled"
  }

  assert {
    condition     = !contains(keys(yamldecode(helm_release.cilium.values[0])), "k8sServicePort")
    error_message = "k8sServicePort should be absent when kube-proxy replacement is disabled"
  }
}

# Verifies that non-default IPAM modes (e.g. 'eni' for EKS native networking) pass through.
run "ipam_mode_eni" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    ipam_mode        = "eni"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).ipam.mode == "eni"
    error_message = "IPAM mode should reflect the input variable"
  }
}

# Verifies a hostname and non-default port pass through to the release values.
run "k8s_service_host_and_port" {
  command = plan

  variables {
    k8s_service_host = "localhost"
    k8s_service_port = 7445
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).k8sServiceHost == "localhost"
    error_message = "k8sServiceHost should reflect the k8s_service_host input"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).k8sServicePort == 7445
    error_message = "k8sServicePort should reflect the k8s_service_port input"
  }
}

# Verifies the chart version is controlled by the cilium_version variable. This
# sets the initial install version; the Flux HelmRelease reconciles to whatever
# version it specifies and owns subsequent upgrades.
run "custom_cilium_version" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    cilium_version   = "1.17.2"
  }

  assert {
    condition     = helm_release.cilium.version == "1.17.2"
    error_message = "Chart version should reflect the cilium_version input"
  }
}

# Verifies operator_replicas=1 passes through (single-node caller wanting to
# avoid the hostPort conflict from two replicas on one node).
run "operator_replicas_one_passes_through" {
  command = plan

  variables {
    k8s_service_host  = "10.5.0.10"
    operator_replicas = 1
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.replicas == 1
    error_message = "operator_replicas=1 input should produce operator.replicas=1 in the release values"
  }
}

# Verifies the chart repository and image registry inputs reach the release, and
# that the defaults point at upstream quay.io.
run "default_image_registry" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).image.repository == "quay.io/cilium/cilium"
    error_message = "Agent image should default to quay.io/cilium/cilium"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.image.repository == "quay.io/cilium/operator"
    error_message = "Operator image should default to quay.io/cilium/operator"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).image.tag == var.image_tags.cilium && yamldecode(helm_release.cilium.values[0]).image.useDigest == false
    error_message = "Agent image tag should follow image_tags, with the digest in the tag"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.image.tag == var.image_tags.operator
    error_message = "Operator image tag should follow image_tags"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).envoy.image.tag == var.image_tags.envoy && yamldecode(helm_release.cilium.values[0]).certgen.image.tag == var.image_tags.certgen
    error_message = "Envoy and certgen image tags should follow image_tags"
  }
}

run "custom_chart_repository_and_image_registry" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    chart_repository = "oci://registry.example.com/charts"
    image_registry   = "registry.example.com:5000/mirror/cilium"
  }

  assert {
    condition     = helm_release.cilium.repository == "oci://registry.example.com/charts"
    error_message = "Repository should reflect the chart_repository input"
  }

  assert {
    condition     = helm_release.cilium.chart == "cilium"
    error_message = "Chart name should stay 'cilium' with a custom repository"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).image.repository == "registry.example.com:5000/mirror/cilium/cilium"
    error_message = "Agent image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.image.repository == "registry.example.com:5000/mirror/cilium/operator"
    error_message = "Operator image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).envoy.image.repository == "registry.example.com:5000/mirror/cilium/cilium-envoy"
    error_message = "Envoy image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).certgen.image.repository == "registry.example.com:5000/mirror/cilium/certgen"
    error_message = "certgen image should be read from image_registry"
  }
}

# Verifies input validation rejects malformed cilium_version, a URL as
# k8s_service_host, an out-of-range k8s_service_port, unsupported ipam_mode,
# and out-of-range operator_replicas.
run "invalid_inputs_fail_validation" {
  command = plan

  variables {
    cilium_version    = "1.16"             # missing patch
    k8s_service_host  = "https://api:6443" # URL, not a host
    k8s_service_port  = 0                  # out of range
    ipam_mode         = "custom"           # not in allowed list
    operator_replicas = 99                 # out of range
    chart_repository  = "quay.io/cilium"   # no scheme
    image_registry    = "https://quay.io/" # scheme and trailing slash
  }

  expect_failures = [
    var.cilium_version,
    var.k8s_service_host,
    var.k8s_service_port,
    var.ipam_mode,
    var.operator_replicas,
    var.chart_repository,
    var.image_registry,
  ]
}

# Verifies a changed cilium_version or chart value plans no change to an existing release.
run "release_created" {
  command = apply

  variables {
    k8s_service_host  = "10.5.0.10"
    cilium_version    = "1.20.5"
    operator_replicas = 1
  }
}

run "version_and_values_changes_are_ignored" {
  command = plan

  variables {
    k8s_service_host  = "10.5.0.10"
    cilium_version    = "1.20.6"
    operator_replicas = 2
  }

  assert {
    condition     = helm_release.cilium.version == "1.20.5"
    error_message = "helm_release.cilium.version should keep the value in state"
  }

  assert {
    condition     = yamldecode(helm_release.cilium.values[0]).operator.replicas == 1
    error_message = "helm_release.cilium.values should keep the value in state"
  }
}
