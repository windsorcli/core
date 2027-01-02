mock_provider "helm" {}

mock_provider "kubernetes" {}

variables {
  image_tags = {
    cilium   = "v1.2.3@sha256:aaaa"
    operator = "v1.2.3@sha256:bbbb"
    envoy    = "v4.5.6@sha256:cccc"
    certgen  = "v0.7.8@sha256:dddd"
  }
}

# Verifies the chart values with the defaults (privileged on, cgroup auto-mount on, no explicit caps).
run "minimal_configuration" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).ipam.mode == "kubernetes"
    error_message = "IPAM mode should default to 'kubernetes'"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).operator.replicas == 2
    error_message = "Default topology is multi-node so operator replicas should be 2 (chart-aligned for controller redundancy)"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).kubeProxyReplacement == true
    error_message = "kubeProxyReplacement should be enabled by default"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).k8sServiceHost == "10.5.0.10"
    error_message = "k8sServiceHost should reflect the k8s_service_host input"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).k8sServicePort == 6443
    error_message = "k8sServicePort should default to 6443"
  }

  assert {
    condition     = !contains(keys(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"])), "securityContext")
    error_message = "securityContext should be absent when privileged, so the chart default applies"
  }

  assert {
    condition     = !contains(keys(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"])), "cgroup")
    error_message = "cgroup should be absent when auto-mount is on, so the chart default applies"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).encryption.ztunnel.image.digest == ""
    error_message = "ztunnel image digest should be pinned to a non-null string regardless of encryption mode"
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
    condition     = contains(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).securityContext.capabilities.ciliumAgent, "NET_ADMIN")
    error_message = "ciliumAgent capabilities should include NET_ADMIN"
  }

  assert {
    condition     = contains(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).securityContext.capabilities.ciliumAgent, "SYS_ADMIN")
    error_message = "ciliumAgent capabilities should include SYS_ADMIN"
  }

  assert {
    condition     = contains(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).securityContext.capabilities.cleanCiliumState, "NET_ADMIN")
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
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).cgroup.autoMount.enabled == false
    error_message = "cgroup.autoMount.enabled should be false"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).cgroup.hostRoot == "/sys/fs/cgroup"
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
    condition     = !contains(keys(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"])), "kubeProxyReplacement")
    error_message = "kubeProxyReplacement should be absent when kube-proxy replacement is disabled"
  }

  assert {
    condition     = !contains(keys(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"])), "k8sServiceHost")
    error_message = "k8sServiceHost should be absent when kube-proxy replacement is disabled"
  }

  assert {
    condition     = !contains(keys(yamldecode(kubernetes_config_map_v1.install.data["values.yaml"])), "k8sServicePort")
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
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).ipam.mode == "eni"
    error_message = "IPAM mode should reflect the input variable"
  }
}

# Verifies a hostname and non-default port pass through to the chart values.
run "k8s_service_host_and_port" {
  command = plan

  variables {
    k8s_service_host = "localhost"
    k8s_service_port = 7445
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).k8sServiceHost == "localhost"
    error_message = "k8sServiceHost should reflect the k8s_service_host input"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).k8sServicePort == 7445
    error_message = "k8sServicePort should reflect the k8s_service_port input"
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
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).operator.replicas == 1
    error_message = "operator_replicas=1 input should produce operator.replicas=1 in the chart values"
  }
}

# Verifies the image registry input reaches the chart values, and that the default
# points at upstream quay.io.
run "default_image_registry" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).image.repository == "quay.io/cilium/cilium"
    error_message = "Agent image should default to quay.io/cilium/cilium"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).operator.image.repository == "quay.io/cilium/operator"
    error_message = "Operator image should default to quay.io/cilium/operator"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).image.tag == var.image_tags.cilium && yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).image.useDigest == false
    error_message = "Agent image tag should follow image_tags, with the digest in the tag"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).operator.image.tag == var.image_tags.operator
    error_message = "Operator image tag should follow image_tags"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).envoy.image.tag == var.image_tags.envoy && yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).certgen.image.tag == var.image_tags.certgen
    error_message = "Envoy and certgen image tags should follow image_tags"
  }
}

run "custom_image_registry" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    image_registry   = "registry.example.com:5000/mirror/cilium"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).image.repository == "registry.example.com:5000/mirror/cilium/cilium"
    error_message = "Agent image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).operator.image.repository == "registry.example.com:5000/mirror/cilium/operator"
    error_message = "Operator image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).envoy.image.repository == "registry.example.com:5000/mirror/cilium/cilium-envoy"
    error_message = "Envoy image should be read from image_registry"
  }

  assert {
    condition     = yamldecode(kubernetes_config_map_v1.install.data["values.yaml"]).certgen.image.repository == "registry.example.com:5000/mirror/cilium/certgen"
    error_message = "certgen image should be read from image_registry"
  }
}

# Verifies input validation rejects malformed cilium_version, a URL as
# k8s_service_host, an out-of-range k8s_service_port, unsupported ipam_mode,
# out-of-range operator_replicas, and addresses in the wrong format.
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
    helm_image        = "https://utils"    # scheme
  }

  expect_failures = [
    var.cilium_version,
    var.k8s_service_host,
    var.k8s_service_port,
    var.ipam_mode,
    var.operator_replicas,
    var.chart_repository,
    var.image_registry,
    var.helm_image,
  ]
}

# Verifies the Job runs from the host network on any node, reads the vendor chart, and
# reaches the API server at k8s_service_host.
run "job_defaults" {
  command = plan

  variables {
    k8s_service_host = "localhost"
    k8s_service_port = 7445
    cilium_version   = "1.17.2"
  }

  assert {
    condition     = kubernetes_job_v1.install.metadata[0].namespace == "kube-system" && kubernetes_job_v1.install.wait_for_completion == true
    error_message = "The Job should run in kube-system and block the apply"
  }

  assert {
    condition     = kubernetes_job_v1.install.spec[0].backoff_limit == 0 && kubernetes_job_v1.install.spec[0].ttl_seconds_after_finished == null
    error_message = "The Job should run once and stay in the cluster"
  }

  assert {
    condition     = kubernetes_job_v1.install.spec[0].template[0].spec[0].host_network == true && kubernetes_job_v1.install.spec[0].template[0].spec[0].dns_policy == "Default"
    error_message = "The Job should use the network and DNS of the node"
  }

  assert {
    condition     = kubernetes_job_v1.install.spec[0].template[0].spec[0].toleration[0].operator == "Exists"
    error_message = "The Job should tolerate every taint"
  }

  assert {
    condition     = length(coalesce(kubernetes_job_v1.install.spec[0].template[0].spec[0].node_selector, {})) == 0
    error_message = "The Job should run on any node by default"
  }

  assert {
    condition     = contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], "CHART_ARGS=oci://quay.io/cilium/charts/cilium")
    error_message = "The chart should come from the official Cilium OCI chart registry with no extra flags"
  }

  assert {
    condition     = contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], "CHART_VERSION=1.17.2")
    error_message = "The chart version should reflect the cilium_version input"
  }

  assert {
    condition = alltrue([
      for e in ["KUBERNETES_SERVICE_HOST=localhost", "KUBERNETES_SERVICE_PORT=7445"] :
      contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], e)
    ])
    error_message = "The Job should reach the API server at k8s_service_host and k8s_service_port"
  }

  assert {
    condition     = jsondecode(local.registry_config).auths == {}
    error_message = "The login should be empty without a username"
  }
}

# Verifies an empty k8s_service_host leaves the API server address to the cluster.
run "job_without_service_host" {
  command = plan

  variables {
    kube_proxy_replacement = false
  }

  assert {
    condition     = !contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : e.name], "KUBERNETES_SERVICE_HOST")
    error_message = "KUBERNETES_SERVICE_HOST should be absent without k8s_service_host"
  }
}

# Verifies the login and the CA of a private registry, and control_plane_only, reach the Job.
run "private_chart_registry" {
  command = plan

  variables {
    k8s_service_host        = "10.5.0.10"
    chart_repository        = "oci://registry.example.com:5000/charts/"
    chart_registry_username = "puller"
    chart_registry_password = "invented"
    chart_registry_ca       = "ROOTA"
    helm_image              = "registry.example.com/windsorcli/utils:1.0.0"
    control_plane_only      = true
  }

  assert {
    condition     = contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], "CHART_ARGS=oci://registry.example.com:5000/charts/cilium --ca-file /tmp/ca.crt")
    error_message = "The Job should read the chart from chart_repository with the CA file"
  }

  assert {
    condition     = kubernetes_config_map_v1.install.data["ca.crt"] == "ROOTA"
    error_message = "The ConfigMap should hold chart_registry_ca"
  }

  assert {
    condition     = nonsensitive(local.registry_config) == jsonencode({ auths = { "registry.example.com:5000" = { auth = base64encode("puller:invented") } } })
    error_message = "The login should use the host and port of chart_repository"
  }

  assert {
    condition     = kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].image == "registry.example.com/windsorcli/utils:1.0.0"
    error_message = "The Job image should reflect the helm_image input"
  }

  assert {
    condition     = kubernetes_job_v1.install.spec[0].template[0].spec[0].node_selector == tomap({ "node-role.kubernetes.io/control-plane" = "" })
    error_message = "The Job should run on a control plane with control_plane_only"
  }
}

# Verifies a plain-HTTP registry adds the --plain-http flag.
run "plain_http_chart_registry" {
  command = plan

  variables {
    k8s_service_host          = "10.5.0.10"
    chart_repository          = "oci://charts.test:5000/windsor"
    chart_registry_plain_http = true
  }

  assert {
    condition     = contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], "CHART_ARGS=oci://charts.test:5000/windsor/cilium --plain-http")
    error_message = "The Job should read the chart over plain HTTP"
  }
}

# Verifies an https:// repository passes as --repo.
run "web_chart_repository" {
  command = plan

  variables {
    k8s_service_host = "10.5.0.10"
    chart_repository = "https://helm.cilium.io"
  }

  assert {
    condition     = contains([for e in kubernetes_job_v1.install.spec[0].template[0].spec[0].container[0].env : "${e.name}=${e.value}"], "CHART_ARGS=cilium --repo https://helm.cilium.io")
    error_message = "The Job should read the chart from the web repository"
  }
}

# Verifies the pod template follows the chart values, so a changed value replaces the Job.
# Helm finds a Docker Hub login only under https://index.docker.io/v1/.
run "docker_hub_chart_registry" {
  command = plan

  variables {
    chart_repository        = "oci://registry-1.docker.io/example"
    chart_registry_username = "puller"
    chart_registry_password = "invented"
  }

  assert {
    condition     = nonsensitive(local.registry_config) == jsonencode({ auths = { "https://index.docker.io/v1/" = { auth = base64encode("puller:invented") } } })
    error_message = "The Docker Hub login should be under the address Helm looks up"
  }
}

# A new resource takes the mocked id, and one updated in place keeps the id of the run before.
run "first_install" {
  command = apply

  override_resource {
    target = kubernetes_job_v1.install
    values = { id = "first" }
  }
}

run "changed_values_replace_the_job" {
  command = apply

  variables {
    operator_replicas = 1
  }

  override_resource {
    target = kubernetes_job_v1.install
    values = { id = "second" }
  }

  assert {
    condition     = kubernetes_job_v1.install.id == "second"
    error_message = "A change of only the ConfigMap should replace the Job"
  }
}
