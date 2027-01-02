#-----------------------------------------------------------------------------------------------------------------------
# Setup
#-----------------------------------------------------------------------------------------------------------------------

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.6.0"
    }
    # Takes helm_release.cilium out of the state in the removed block.
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Cilium Bootstrap
#-----------------------------------------------------------------------------------------------------------------------
# Pods have no network before Cilium runs, so a Job installs it before Flux starts. The Flux
# HelmRelease in kustomize/cni/ adopts the release and owns every later change.
#
# The values below deliberately overlap with the Flux HelmRelease base so the two agree on
# the baseline (IPAM mode, kube-proxy wiring, operator replicas, Talos capabilities).

locals {
  chart_is_oci = startswith(var.chart_repository, "oci://")

  # Host and port of the chart registry, the key of its login.
  chart_registry = split("/", split("://", var.chart_repository)[1])[0]

  # Arguments of helm pull that select the chart, its CA file, and plain HTTP.
  chart_args = concat(
    local.chart_is_oci ? ["${trimsuffix(var.chart_repository, "/")}/cilium"] : ["cilium", "--repo", var.chart_repository],
    var.chart_registry_ca != "" ? ["--ca-file", "/tmp/ca.crt"] : [],
    local.chart_is_oci && var.chart_registry_plain_http ? ["--plain-http"] : [],
  )

  # Docker config.json with the chart registry login, and no entry without a username.
  registry_config = jsonencode({
    auths = {
      for host in var.chart_registry_username != "" ? [local.chart_registry] : [] : host => {
        auth = base64encode("${var.chart_registry_username}:${var.chart_registry_password}")
      }
    }
  })

  values = yamlencode(merge(
    {
      # IPAM mode is baked into node state; changing it post-install forces pod IP churn.
      # Must match the Flux-managed value.
      ipam = {
        mode = var.ipam_mode
      }

      # Operator replicas MUST match the Flux-managed value.
      operator = {
        replicas = var.operator_replicas
        # The chart appends a cloud suffix (e.g. -generic) to this repository.
        image = {
          repository = "${var.image_registry}/operator"
          tag        = var.image_tags.operator
          useDigest  = false
        }
      }

      # Image repositories follow var.image_registry so a mirror registry can serve every
      # image the bootstrap install pulls. Each tag carries its digest.
      image = {
        repository = "${var.image_registry}/cilium"
        tag        = var.image_tags.cilium
        useDigest  = false
      }
      envoy = {
        image = {
          repository = "${var.image_registry}/cilium-envoy"
          tag        = var.image_tags.envoy
          useDigest  = false
        }
      }
      certgen = {
        image = {
          repository = "${var.image_registry}/certgen"
          tag        = var.image_tags.certgen
          useDigest  = false
        }
      }

      # ztunnel encryption is unused (encryption.type stays at its ipsec default); the
      # digest must still be a non-null string to satisfy the chart's values schema.
      encryption = {
        ztunnel = {
          image = {
            digest = ""
          }
        }
      }

      # Must be a non-null string to satisfy the chart's values schema.
      endpointPolicyUpdateTimeoutDuration = ""
    },

    # kube-proxy replacement: set k8sServiceHost/k8sServicePort so Cilium can reach the API
    # server before its own eBPF service proxy is active.
    { for k, v in {
      kubeProxyReplacement = true
      k8sServiceHost       = var.k8s_service_host
      k8sServicePort       = var.k8s_service_port
    } : k => v if var.kube_proxy_replacement },

    # Non-privileged mode: grant the explicit Linux capabilities Cilium needs instead of
    # running with full privileged=true. The capability list is fixed (upstream-recommended
    # minimum set); privileged-or-not is the caller's decision.
    { for k, v in {
      securityContext = {
        capabilities = {
          ciliumAgent      = ["CHOWN", "KILL", "NET_ADMIN", "NET_RAW", "IPC_LOCK", "SYS_ADMIN", "SYS_RESOURCE", "DAC_OVERRIDE", "FOWNER", "SETGID", "SETUID"]
          cleanCiliumState = ["NET_ADMIN", "SYS_ADMIN", "SYS_RESOURCE"]
        }
      }
    } : k => v if !var.privileged },

    # Skip Cilium's cgroup auto-mount on hosts that mount cgroups at init; point at the
    # standard cgroup v2 path (/sys/fs/cgroup) so the agent uses the existing mount.
    { for k, v in {
      cgroup = {
        autoMount = {
          enabled = false
        }
        hostRoot = "/sys/fs/cgroup"
      }
    } : k => v if !var.cgroup_auto_mount }
  ))
}

# The ServiceAccount is the identity of the install Job.
resource "kubernetes_service_account_v1" "install" {
  metadata {
    name      = "cilium-install"
    namespace = "kube-system"
  }
}

# The ClusterRoleBinding gives the Job cluster-admin, since the chart creates CRDs and cluster roles.
resource "kubernetes_cluster_role_binding_v1" "install" {
  metadata {
    name = "cilium-install"
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "cluster-admin"
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.install.metadata[0].name
    namespace = "kube-system"
  }
}

# The ConfigMap holds the install script, the chart values, and the CA of the chart registry.
resource "kubernetes_config_map_v1" "install" {
  metadata {
    name      = "cilium-install"
    namespace = "kube-system"
  }
  data = {
    "install.sh"  = file("${path.module}/install.sh")
    "values.yaml" = local.values
    "ca.crt"      = var.chart_registry_ca
  }
}

# The Secret holds the chart registry login in write-only data, which keeps it out of the state.
resource "kubernetes_secret_v1" "install" {
  metadata {
    name      = "cilium-install"
    namespace = "kube-system"
  }
  data_wo          = { "config.json" = local.registry_config }
  data_wo_revision = parseint(substr(sha256(local.registry_config), 0, 8), 16)
}

# The Job installs Cilium from the host network and blocks the apply until Cilium works.
resource "kubernetes_job_v1" "install" {
  metadata {
    name      = "cilium-install"
    namespace = "kube-system"
  }
  spec {
    backoff_limit = 0
    template {
      metadata {
        labels = {
          app = "cilium-install"
        }
        # Replaces the Job when its script, values, or CA change.
        annotations = {
          "windsorcli.dev/config-hash" = sha256(jsonencode(kubernetes_config_map_v1.install.data))
        }
      }
      spec {
        service_account_name = kubernetes_service_account_v1.install.metadata[0].name
        host_network         = true
        dns_policy           = "Default"
        restart_policy       = "Never"
        node_selector        = var.control_plane_only ? { "node-role.kubernetes.io/control-plane" = "" } : {}
        toleration {
          operator = "Exists"
        }
        security_context {
          run_as_non_root = true
          run_as_user     = 65532
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }
        container {
          name  = "helm"
          image = var.helm_image
          # --ca-file trusts only the file it names, so the file also gets the public roots.
          command = ["/bin/sh", "-c", "cat /etc/ssl/certs/ca-certificates.crt /config/ca.crt > /tmp/ca.crt && exec /bin/sh /config/install.sh"]
          # Puts the end of a failed log in the pod status, which is readable before the kubelet serves logs.
          termination_message_policy = "FallbackToLogsOnError"
          env {
            name  = "CHART_ARGS"
            value = join(" ", local.chart_args)
          }
          env {
            name  = "CHART_VERSION"
            value = var.cilium_version
          }
          env {
            name  = "HOME"
            value = "/tmp"
          }
          env {
            name  = "HELM_REGISTRY_CONFIG"
            value = "/login/config.json"
          }
          # No Service address answers before Cilium replaces kube-proxy.
          dynamic "env" {
            for_each = var.k8s_service_host != "" ? {
              KUBERNETES_SERVICE_HOST = var.k8s_service_host
              KUBERNETES_SERVICE_PORT = tostring(var.k8s_service_port)
            } : {}
            content {
              name  = env.key
              value = env.value
            }
          }
          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }
          volume_mount {
            name       = "config"
            mount_path = "/config"
            read_only  = true
          }
          volume_mount {
            name       = "login"
            mount_path = "/login"
            read_only  = true
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.install.metadata[0].name
          }
        }
        volume {
          name = "login"
          secret {
            secret_name = kubernetes_secret_v1.install.metadata[0].name
          }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
  wait_for_completion = true
  timeouts {
    create = "15m"
  }
  depends_on = [kubernetes_cluster_role_binding_v1.install]
}

#-----------------------------------------------------------------------------------------------------------------------
# State migration blocks
#-----------------------------------------------------------------------------------------------------------------------

# Cilium MUST keep running when the release leaves the state.
removed {
  from = helm_release.cilium
  lifecycle {
    destroy = false
  }
}
