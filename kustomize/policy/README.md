---
title: Policy add-on
description: Kyverno admission controller and the cluster's baseline policies.
---

# Policy

Kyverno is the policy engine. The add-on is a `flux:` system entry
(`policy`) so Flux can reconcile the operator (CRDs + workloads) before
the ValidatingPolicy/MutatingPolicy CRs that depend on those CRDs.
`install` installs the Kyverno Helm release, with optional patches that
enable the reports and cleanup controllers. `resources` applies the
baseline policies that this blueprint relies on, and implicitly depends
on `install`
(compiled name: `policy-install` / `policy-resources`).

The baseline policies match Pods in `system-*` namespaces and in
namespaces labeled `policy.windsorcli.dev/managed: true`. Workload
namespaces that opt out (label set to `false`) or unlabeled
non-`system-*` namespaces aren't subject to these policies.

Kyverno 1.20 does not run the `kyverno.io` kinds `ClusterPolicy`,
`Policy`, `CleanupPolicy`, `ClusterCleanupPolicy` or `PolicyException`, and
the upgrade does not stop when the cluster has them. Policies you add MUST
use the `policies.kyverno.io/v1` kinds; see Kyverno's
[migration guide](https://kyverno.io/docs/guides/migration-to-cel/).

## Architecture

```mermaid
flowchart LR
  req[Pod create / update<br/>system-* or labeled ns]
  api[kube-apiserver]
  pod[Admitted / mutated pod]

  subgraph systempolicy[system-policy]
    admission[admission-controller<br/>validate + mutate webhook]
    background[background-controller]
    reports[reports-controller · opt-in]
    cleanup[cleanup-controller · opt-in]
    policies[Policies:<br/>require-image-digest<br/>resource-limits-requests]
  end

  req ==> api
  api -. calls webhook .-> admission
  admission -. evaluates .-> policies
  admission -. allow / deny / mutate .-> api
  api ==> pod
  background -. audits running pods against .-> policies
  flux[Flux] -. installs .-> admission & background & reports & cleanup
```

The admission controller blocks Pod admission when a Deny policy
fails. The background controller audits existing Pods against Audit
policies and writes Events and PolicyReports (the latter only when
`kyverno/reports` is enabled).

## Webhook availability

A webhook with `failurePolicy: Fail` rejects matching requests when the
admission controller is unreachable, so an unavailable Kyverno can lock
out resource creation. Three things bound that risk:

- The webhook `namespaceSelector` excludes `kube-system` and the GitOps
  namespace (`FLUX_SYSTEM_NAMESPACE`, default `system-gitops`). The
  kube-apiserver honours this even when Kyverno is down, so Flux can
  always reconcile a recovery.
- Validating policies and tightly scoped mutating policies stay `Fail`.
  Fail closed is the safe default for a security gate or a CA-trust
  injection, and a label or namespace match keeps the blast radius small.
  Broad, cosmetic mutations such as the localhost DNS-target injection
  use `Ignore` so they fail open.
- On `topology == 'ha'`, `kyverno/ha` runs the controller with three
  replicas and a PDB so the webhook backend stays reachable through
  drains and rollouts.

## Recipes

### Baseline (admission + policies)

```yaml
flux:
  - name: policy
    install:
      components: [kyverno]
      timeout: 30m
    resources:
      - components:
          - kyverno/resource-limits-requests
          - kyverno/require-image-digest
        timeout: 5m
```

This is what `policies.enabled: true` materializes (the default).

### With Policy Reports

```yaml
flux:
  - name: policy
    install:
      components: [kyverno, kyverno/reports]
```

Set `policies.reporting: enabled`. PolicyReport and
ClusterPolicyReport CRs are written for every evaluation, suitable
for ingest by Policy Reporter or Grafana dashboards.

### With Cleanup Policies

```yaml
flux:
  - name: policy
    install:
      components: [kyverno, kyverno/cleanup]
```

Set `policies.cleanup: enabled`. The blueprint ships no
`CleanupPolicy` CRs out of the box, so enable this only if you intend
to add your own.


## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `FLUX_SYSTEM_NAMESPACE` | always (defaults to `system-gitops`) | Namespace excluded from the Kyverno admission webhooks alongside `kube-system`, so Flux can always reconcile even if the admission controller is unavailable. |

## Components — `policy-install`

### `kyverno`

_Enabled when always._

Helm release of Kyverno in `system-policy`. Installs the admission, background, and reports controllers (the cleanup controller is disabled at this layer; opt in via `kyverno/cleanup`). NO_COLOR is set on the admission and background containers.

### `kyverno/reports`

_Enabled when `policies.reporting == 'enabled'`._

Patches the kyverno HelmRelease to set `reportsController.enabled: true` so PolicyReport / ClusterPolicyReport CRs are written for evaluated policies.

### `kyverno/cleanup`

_Enabled when `policies.cleanup == 'enabled'`._

Patches the kyverno HelmRelease to set `cleanupController.enabled: true` so CleanupPolicy / ClusterCleanupPolicy CRs are executed on their cron schedules. Disabled by default because the blueprint ships no CleanupPolicy resources.

### `kyverno/ha`

_Enabled when `topology == 'ha'`._

Patches the kyverno HelmRelease to run the admission controller with `replicas: 3` and a PodDisruptionBudget, keeping the webhook backend reachable during node drains and rollouts (pod anti-affinity is on by default).

## Components — `policy-resources`

### `kyverno/resource-limits-requests`

_Enabled when `policies.resource_limits_requests != 'disabled'`._

ValidatingPolicy `resource-limits-requests` (Audit) that every container has CPU and memory `resources.limits` + `resources.requests` set. Matches Pods in `system-*` namespaces and namespaces labeled `policy.windsorcli.dev/managed: true`. Skips `kube-system`.

### `kyverno/require-image-digest`

_Enabled when `policies.require_image_digest != 'disabled'`._

ValidatingPolicy `require-image-digest` (Deny) that every container image reference includes a `sha256:` digest (`repo:tag@sha256:…` or `repo@sha256:…`). Same namespace match scope as `resource-limits-requests`, plus an exemption for the Flux namespace (labelled `app.kubernetes.io/part-of: flux`) whose operator-installed controllers are version-pinned rather than digest-pinned. Skips updates that leave the spec of a deleted object unchanged.

### `kyverno/chart-registry`

_Enabled when `charts.registry` is set, or is unset and the `*` entry in `registries` has an `endpoint`._

ValidatingPolicy `require-chart-registry` (Deny) that every HelmRepository, and every OCIRepository that selects the Helm chart layer, has a URL under the chart registry. Matches chart sources in every namespace. Skips updates that leave the spec of a deleted object unchanged.

### `kyverno (resources)`

_Enabled when always._

RBAC and a Job that retries a dry-run Pod create until Kyverno's admission webhook actually answers (allowed or denied), gating `policy-resources`' Ready condition. Kyverno's own readiness probe only validates its TLS certificate, not webhook reachability, so object status reports ready minutes before real admission calls succeed; this issues one instead.


## See also

- [contexts/_template/facets/platform-base.yaml](../../contexts/_template/facets/platform-base.yaml) for the canonical wiring for both facets.
- [kustomize/policy/resources/kyverno/resource-limits-requests/validating-policy.yaml](resources/kyverno/resource-limits-requests/validating-policy.yaml) for the Audit policy.
- [kustomize/policy/resources/kyverno/require-image-digest/validating-policy.yaml](resources/kyverno/require-image-digest/validating-policy.yaml) for the Deny policy.
- Related add-ons: [observability](../observability/) (`grafana/dashboards/*` for Kyverno metrics if added), [cni](../cni/) (depends on `policy-resources` for the cilium/gateway LBIPAM MutatingPolicy).
