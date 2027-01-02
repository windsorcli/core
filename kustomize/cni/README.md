---
title: CNI add-on
description: Cilium as the cluster CNI, bootstrapped via Terraform and adopted by Flux.
---

# CNI

Cilium is the only CNI driver this blueprint installs. Other CNIs
(flannel on docker-desktop, AKS's managed CNI) bypass this add-on
entirely when `cluster.cni.driver` is not `cilium`.

## Architecture

```mermaid
flowchart LR
  tf[Terraform<br/>cni/cilium]
  flux[Flux helm-controller]

  subgraph systemcni[system-cni]
    helmrel[HelmRelease cilium]
  end

  subgraph kubesystem[kube-system]
    agent[DaemonSet cilium-agent]
    operator[Deployment cilium-operator]
    hubble[Hubble Relay + UI]
  end

  tf -.bootstrap.-> helmrel
  flux ==adopt==> helmrel
  helmrel --> agent
  helmrel --> operator
  helmrel --> hubble
```

The pattern is bootstrap-then-adopt. Terraform installs Cilium first
with the Job `kube-system/cilium-install`, because Flux can't reconcile
until pod networking is up. Flux then adopts the running HelmRelease so
day-2 changes flow through GitOps. The HelmRelease CR lives in
`system-cni`, and the Cilium workloads deploy into `kube-system` per
upstream convention.

## Recipes

### Talos default

```yaml
flux:
  - name: cni
    dependsOn: [policy-resources, telemetry-install]
    install:
      components: [cilium, cilium/talos, cilium/prometheus, cilium/hubble, cilium/l2, cilium/encryption]
      substitutions:
        k8s_service_host: localhost
        k8s_service_port: "7445"
        cluster_name: local
        operator_replicas: "2"
      timeout: 15m
    resources:
      - components: [cilium/l2, cilium/l2/pool]
        substitutions:
          loadbalancer_start_ip: 10.5.1.10
          loadbalancer_end_ip: 10.5.1.30
```

### Talos with Cilium as the gateway driver

Adds `cilium/gateway`. The `gateway-install` dependency is contributed by
`option-gateway` so the Gateway API CRDs exist before cilium-operator
starts.

```yaml
components: [cilium, cilium/talos, cilium/gateway, cilium/prometheus, cilium/hubble, cilium/l2, cilium/encryption]
dependsOn:  [policy-resources, telemetry-install, gateway-install]
```

### EKS

No Talos-specific patches and no L2 announcer, because the AWS LB
Controller handles LB. `k8s_service_host` is parsed from the cluster
Terraform output.

```yaml
components: [cilium, cilium/prometheus, cilium/hubble, cilium/encryption]
substitutions:
  k8s_service_host: <from terraform_output('cluster', 'cluster_endpoint')>
```

## Operations

If Cilium pods crash-loop with `Operation not permitted` on Talos, the
`cilium/talos` component is missing or its capabilities patch didn't
apply.

If `cilium-operator` doesn't create a Gateway controller, the Gateway
API CRDs were not present at start. Restart `cilium-operator` after the
CRDs are installed.

If the Cilium gateway Service has no LB IP, verify the
`cilium-gateway-lbipam-sharing` MutatingPolicy is `Ready` and the
`cilium-lbipam-config` ConfigMap in `system-gateway` exists.

If `HelmRelease/cilium` reports `no matches for kind
CiliumLoadBalancerIPPool`, the Cilium chart installs those CRDs and
reconciling Flux too early can race the install. Re-reconcile.

If the first install fails, `windsor exec -- kubectl describe pod --namespace
kube-system --selector app=cilium-install` shows the reason under `Message`.

The Terraform Job sets the Cilium chart version and values only at the
first install, and Flux makes every later change. If the operator replica
count changes right after a new cluster starts, the Terraform
`operator_replicas` and the Flux substitution disagree. Both have to
derive from `topology`.

## Security

`system-cni` has no PSA labels. Cilium workloads live in `kube-system`
with host networking and restricted Linux capabilities (full set on
non-Talos, explicit set on Talos via `cilium/talos`).

`kubeProxyReplacement: true` means Cilium replaces kube-proxy entirely.
Removing this add-on does not restore kube-proxy.

Hubble TLS certificates rotate via an in-cluster CronJob, so
cert-manager is not required for Hubble.

`cilium/encryption` encrypts pod traffic that crosses nodes with
WireGuard. Cilium generates and distributes each node's key itself.
Traffic between two pods on the same node never leaves that node and
stays unencrypted.


## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `k8s_service_host` | always | API server hostname Cilium reaches before its eBPF service rules are active. `localhost` on Talos, where KubePrism serves the API on every node; on EKS parsed from the cluster Terraform output. |
| `k8s_service_port` | optional | API server port for `k8s_service_host`. `7445` (KubePrism) on Talos, `443` on EKS; defaults to `6443`. |
| `cluster_name` | always | Cilium cluster identity stamped onto Hubble flows, metrics, and (if enabled) ClusterMesh routing. Sourced from the Windsor context name (top-level `id` in `values.yaml`). |
| `operator_replicas` | always | 1 on single-node clusters (avoids pending pods + Lease churn), 2 otherwise. Set from `topology`. |
| `loadbalancer_start_ip` | `cilium/l2/pool` is enabled | Start of the LBIPAM IP pool. Stamped onto `CiliumLoadBalancerIPPool/default`. |
| `loadbalancer_end_ip` | `cilium/l2/pool` is enabled | End of the LBIPAM IP pool. |

## Components

### `cilium`

_Enabled when always._

Helm release of Cilium in `system-cni`, targeting `kube-system`. `kubeProxyReplacement: true`, `ipam.mode: kubernetes`, base values.

### `cilium/talos`

_Enabled when platform is Talos._

Replaces full privileged mode with explicit Linux capabilities (CHOWN, NET_ADMIN, etc.) and disables cgroup auto-mount (Talos already mounts cgroups at boot).

### `cilium/gateway`

_Enabled when `gateway.driver: cilium`._

Enables `gatewayAPI` on Cilium and ships a Kyverno MutatingPolicy that injects LBIPAM sharing annotations onto Cilium-owned Gateway services. Fixes a create-then-patch race in cilium-operator that would otherwise prevent IP sharing on first reconcile.

### `cilium/prometheus`

_Enabled when `telemetry.metrics.enabled: true`._

Enables Prometheus on the operator, agent, and `cilium-envoy` and creates a ServiceMonitor for each.

### `cilium/hubble`

_Enabled when always._

Hubble metrics (dns, drop, port-distribution, tcp, flow, icmp, http), Hubble Relay, Hubble UI, and the cronJob-based TLS rotation method (avoids a bug where `helm` mode re-renders server-secret on every upgrade).

### `cilium/encryption`

_Enabled unless `cluster.cni.encryption: false`. Off by default in workstation contexts._

Sets `encryption.type: wireguard` on the HelmRelease. WireGuard adds per-packet overhead, and Cilium lowers the pod MTU to fit it.

### `cilium/l2`

_Enabled when platform is Talos._

Present in both tiers under the same name. The install tier enables `l2announcements` on the HelmRelease. The resources tier (`cni-resources`) creates `CiliumL2AnnouncementPolicy/default` announcing on all interfaces, after the chart has installed its CRD. Replaces kube-vip and MetalLB on Talos.

| Variant | Enabled when | Effect |
|---|---|---|
| `pool` | `network.loadbalancer_ips` is set | `CiliumLoadBalancerIPPool/default` with the configured range, for Services that do not pin an IP. Each gateway's address lives in its own pool from the gateway add-on. |

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `policy-resources` | `policies.enabled: true` or `gateway.driver: cilium` | Re-rolls Cilium pods after Kyverno's mutation policies are live. When `cilium/gateway` is active, also provides the Kyverno CRDs the LBIPAM sharing MutatingPolicy depends on. |
| `telemetry-install` | `telemetry.metrics.enabled: true` or `telemetry.logs.enabled: true` | The `cilium/prometheus` ServiceMonitor and the Hubble ServiceMonitor target Prometheus from telemetry. |


## See also

- [contexts/_template/facets/option-cni.yaml](../../contexts/_template/facets/option-cni.yaml) for the canonical wiring.
- [terraform/cni/cilium/](../../terraform/cni/cilium/) for the Terraform bootstrap module.
- Related add-ons: [policy](../policy/), [telemetry](../telemetry/), [gateway](../gateway/), [csi](../csi/), [lb](../lb/).
