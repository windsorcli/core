# Kustomize Timeout and Interval Guidelines

## Quick Reference

### Timeout Formula

```
timeout = (number_of_images × 4-5min) + 50% buffer
```

| Images | Timeout |
|--------|---------|
| 1 | 10m |
| 2 | 10m |
| 3-4 | 20m |
| 5+ | 30m |

### Interval Guidelines

| Component Type | Interval |
|---------------|----------|
| Critical path (blocks others) | 5m |
| Standard | 5m |
| Heavy/stable (Prometheus, Grafana, etc.) | 10m |
| HelmRepositories | 10m |

## HelmRelease Configuration

### Counting Images

Count all container images explicitly configured in the HelmRelease `values` section:
- Main application image
- Sidecar images
- Init container images
- Operator images (if separate from main)

**Example:**
```yaml
values:
  image:
    tag: v1.0.0          # 1 image
  sidecar:
    image:
      tag: v2.0.0        # +1 image = 2 total → 10m timeout
```

### Setting Timeout and Interval

Configure in `kustomize/*/helm-release.yaml`:

```yaml
spec:
  interval: 5m          # Standard: 5m, Heavy: 10m
  timeout: 10m          # Based on image count (see table above)
```

### Setting Install and Upgrade Strategy

A HelmRelease that sets `install.strategy.name: RetryOnFailure` MUST set `upgrade.strategy.name: RetryOnFailure`, and MUST NOT set `upgrade.remediation`:

```yaml
spec:
  install:
    strategy:
      name: RetryOnFailure
      retryInterval: 5m
  upgrade:
    strategy:
      name: RetryOnFailure
      retryInterval: 5m
```

Flux retries a failed install as an upgrade. With `upgrade.remediation`, the first failed retry calls for a rollback, and a release that never installed has no revision to roll back to. The HelmRelease then stays `Stalled` with reason `MissingRollbackTarget`, even after the cause of the failure is gone, until its spec changes or someone forces a reconcile.

With `upgrade.strategy.name: RetryOnFailure`, Flux does not roll back a failed upgrade. The failed revision stays in place, and Flux retries it every `retryInterval`.

## Chart Sources

Every chart source sets `interval: 10m`, and every chart MUST be pullable from `charts.registry`. `task charts:check` enforces the rules below in CI.

A chart published as OCI uses an `oci-repository.yaml` holding one OCIRepository per chart, named after its HelmRelease. The URL defaults to the vendor and switches to the chart registry through the `chart_registry` substitution. The chart registry is `charts.registry`, or the `endpoint` of the `*` entry in `registries` when `charts.registry` is unset. An empty `charts.registry` selects the vendors. The HelmRelease references it with `chartRef`:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: kyverno
  namespace: system-gitops
spec:
  interval: 10m
  url: ${chart_registry:=oci://ghcr.io/kyverno/charts}/kyverno
  ref:
    # renovate: datasource=docker depName=ghcr.io/kyverno/charts/kyverno package=ghcr.io/kyverno/charts/kyverno
    tag: 3.10.0
  insecure: ${chart_registry_insecure:=false}
  serviceAccountName: ${chart_registry_service_account:=default}
  certSecretRef:
    name: ${chart_registry_ca_secret:=''}
  layerSelector:
    mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
    operation: copy
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: kyverno
  namespace: system-policy
spec:
  chartRef:
    kind: OCIRepository
    name: kyverno
    namespace: system-gitops
```

Every chart OCIRepository MUST be in `system-gitops`, and its name MUST be unique there across all blueprints of the context. The names in `sources` of `blueprint.yaml` are also OCIRepository names in `system-gitops`. A blueprint that installs a chart with a common name, such as `postgresql`, SHOULD put its own name in front, as in `home-postgresql`.

A chart published only over HTTP keeps a `helm-repository.yaml` HelmRepository, named after its HelmRelease and used by no other release, and `spec.chart` in its HelmRelease. Next to it, a `chart-registry/` component replaces the HelmRepository with an OCIRepository at `${chart_registry:-}/<chart name>` and switches the HelmRelease to `chartRef`. Its `ref.tag` MUST match the HelmRelease's `spec.chart.spec.version`, under the same renovate annotation. Facets add the component after the base component when `chart_registry != ''`.

A chart lives in `charts.registry` at `<chart name>:<chart version>`, the reference `helm push` writes, so every pinned version MUST be the chart's `Chart.yaml` version. The reference has no other path segments, so chart names MUST be unique across everything core installs. To fill a registry for one context, run `windsor show artifacts --charts-to <registry> -o flux-mirror | flux mirror sync -`. Every OCIRepository MUST set `insecure: ${chart_registry_insecure:=false}`, which is true only when the chart registry is a workstation registry or uses the `http://` scheme.

When the charts come from the `*` entry in `registries`, Flux logs in with the `username` and `password` of that entry. A URL in `charts.registry` gets no login. Flux trusts the roots in `pki.trusted_cas` for an HTTPS chart registry. The CLI creates the Secrets `chart-registry-login` and `chart-registry-ca` in `system-gitops`, and Flux takes the login from the image pull Secret of the ServiceAccount `chart-registry`. Every OCIRepository MUST set `serviceAccountName: ${chart_registry_service_account:=default}` and `certSecretRef.name: ${chart_registry_ca_secret:=''}`. A blueprint that uses core as a source gets the login and the CA with the same fields, and MUST NOT declare its own Secrets or ServiceAccount for them.

Terraform installs the Cilium and Flux charts, and its Helm provider reads neither the login nor `pki.trusted_cas`. When the `*` entry needs one of them, Terraform pulls these charts from the vendor. For a registry that needs only the private CA, set `charts.registry` to its URL and add the CA to the roots of the machine that runs `windsor`. Terraform then pulls from that registry.

To test the chart registry on a Colima workstation context, set `charts.registry` to `<name>.<dns domain>:5000/windsor`. The workstation then runs a local registry called `<name>` and the chart sources pull from it over plain HTTP. Run `windsor up` once without `charts.registry`. Then set `charts.registry` and run `windsor apply terraform workstation` to create the registry. Flux Mirror pushes over plain HTTP only to localhost or a private IP, so copy the charts into it with `windsor show artifacts --charts-to <registry IP>:5000/windsor -o flux-mirror | flux mirror sync -`, and run `windsor up` again. Terraform pulls the Cilium and Flux charts from the vendor, because its Helm provider cannot pull over plain HTTP.

## Kustomization Configuration

Set in `contexts/_template/features/*.yaml`:

**Kustomization timeout = max(contained HelmRelease timeouts)**

```yaml
kustomize:
- name: policy-base
  timeout: 30m          # Max of contained HelmReleases
  interval: 5m            # Standard: 5m, Heavy: 10m
```
