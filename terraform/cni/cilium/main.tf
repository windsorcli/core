#-----------------------------------------------------------------------------------------------------------------------
# Setup
#-----------------------------------------------------------------------------------------------------------------------

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
  }
}

#-----------------------------------------------------------------------------------------------------------------------
# Cilium Bootstrap
#-----------------------------------------------------------------------------------------------------------------------
# Cilium is installed here (before Flux) so that pod networking is available when the GitOps
# controllers start. The Flux HelmRelease in kustomize/cni/cilium/ adopts this release via
# matching releaseName + storageNamespace and owns day-2 feature configuration
# (hubble, gateway, prometheus, l2, bpf perf, cluster identity).
#
# The values below deliberately overlap with the Flux HelmRelease base so the two agree on
# the baseline (IPAM mode, kube-proxy wiring, operator replicas, Talos capabilities).
# reuse_values makes re-applying this baseline (e.g. a later `windsor up`) merge onto
# whatever Flux has already layered on top, instead of overwriting the release back to
# this minimal set — so Flux-owned features (hubble, gateway, l2, prometheus) survive
# a bootstrap re-run instead of disappearing until Flux's next reconcile.
#
# version is ignored after creation. Flux owns chart upgrades and records the adopted release
# as <version>+<manifest digest prefix>, which never equals var.cilium_version.

resource "helm_release" "cilium" {
  repository   = var.chart_repository
  chart        = "cilium"
  name         = "cilium"
  reuse_values = true
  # renovate: datasource=docker depName=quay.io/cilium/charts/cilium package=quay.io/cilium/charts/cilium
  version   = var.cilium_version
  namespace = "kube-system"
  wait      = true
  timeout   = 600

  # Adopt resources that exist in the cluster without Helm ownership labels (e.g.
  # cilium-ca, recreated by the chart's certgen Job when running with
  # hubble.tls.auto.method=cronJob) instead of failing on upgrade.
  take_ownership = true

  lifecycle {
    ignore_changes = [version]
  }

  values = [yamlencode(merge(
    {
      # IPAM mode is baked into node state; changing it post-install forces pod IP churn.
      # Must match the Flux-managed value.
      ipam = {
        mode = var.ipam_mode
      }

      # Operator replicas must match the Flux-managed value so re-runs of this module
      # don't flap the deployment between Flux reconciles. Caller decides the count
      # (single-node → 1, everything else → 2); see var.operator_replicas.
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

      # Must be a non-null string to satisfy the chart's values schema; reuse_values
      # would otherwise carry forward a stale null from a prior release.
      endpointPolicyUpdateTimeoutDuration = ""
    },

    # kube-proxy replacement: set k8sServiceHost/k8sServicePort so Cilium can reach the API
    # server before its own eBPF service proxy is active.
    var.kube_proxy_replacement ? {
      kubeProxyReplacement = true
      k8sServiceHost       = var.k8s_service_host
      k8sServicePort       = var.k8s_service_port
      } : {
      kubeProxyReplacement = null
      k8sServiceHost       = null
      k8sServicePort       = null
    },

    # Non-privileged mode: grant the explicit Linux capabilities Cilium needs instead of
    # running with full privileged=true. The capability list is fixed (upstream-recommended
    # minimum set); privileged-or-not is the caller's decision.
    var.privileged ? {
      securityContext = null
      } : {
      securityContext = {
        capabilities = {
          ciliumAgent      = ["CHOWN", "KILL", "NET_ADMIN", "NET_RAW", "IPC_LOCK", "SYS_ADMIN", "SYS_RESOURCE", "DAC_OVERRIDE", "FOWNER", "SETGID", "SETUID"]
          cleanCiliumState = ["NET_ADMIN", "SYS_ADMIN", "SYS_RESOURCE"]
        }
      }
    },

    # Skip Cilium's cgroup auto-mount on hosts that mount cgroups at init; point at the
    # standard cgroup v2 path (/sys/fs/cgroup) so the agent uses the existing mount.
    var.cgroup_auto_mount ? {
      cgroup = null
      } : {
      cgroup = {
        autoMount = {
          enabled = false
        }
        hostRoot = "/sys/fs/cgroup"
      }
    }
  ))]
}
