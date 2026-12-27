---
title: Telemetry
description: kube-prometheus-stack and FluentBit for cluster-level metrics and log collection.
---

The cluster's metrics and log-collection layer. Prometheus scrapes
workloads, and FluentBit ships logs to whatever downstream the
observability add-on wires up. `telemetry.metrics.enabled` and
`telemetry.logs.enabled` turn the two halves on independently.

The add-on is a `flux:` system entry (`telemetry`) so Flux can install
the chart-level CRDs before the cluster-resource CRs that depend on
them. `install` ships the Helm releases (kube-prometheus-stack,
fluent-operator, filebeat as the Elasticsearch alternative).
`resources` ships ServiceMonitors, PrometheusRules, and the
ClusterFluentBitConfig / ClusterInput / ClusterFilter / ClusterParser
CRs, and implicitly depends on `install` (compiled name:
`telemetry-install` / `telemetry-resources`).

`prometheus`, `prometheus/flux`, and `fluentbit` each name a component
in both tiers.
The same literal name points at the Helm release in `telemetry/install/`
and at the consuming CR set in `telemetry/resources/`. The tables
below disambiguate with `install/` and `resources/` prefixes. Facet
authors still write the bare names (`components: [prometheus]`), and
the prefix resolves from the tier.

The namespace runs at PSA `privileged` because some components
(FluentBit reading the host log path, metrics-server with host
networking) need it.

## Architecture

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemtelemetry[system-telemetry]
    prom_hr[HelmRelease kube-prometheus-stack]
    fb_hr[HelmRelease fluent-operator]
    ms_hr[HelmRelease metrics-server]
    x509_hr[HelmRelease x509-certificate-exporter]

    prom[Prometheus + Alertmanager<br/>+ node-exporter + ksm]
    fb_ds[FluentBit DaemonSet]
    ms[metrics-server]

    sm[ServiceMonitors<br/>+ PrometheusRules]
    fb_crs[ClusterInput<br/>ClusterFilter<br/>ClusterParser]
  end

  hostlogs[(host log paths<br/>containerd + systemd)]
  observability[(observability add-on<br/>Grafana / log store)]

  flux ==> prom_hr & fb_hr & ms_hr & x509_hr
  prom_hr --> prom
  fb_hr --> fb_ds
  ms_hr --> ms
  sm -.scraped by.-> prom
  fb_crs -.config.-> fb_ds
  fb_ds -.reads.-> hostlogs
  fb_ds -.ships.-> observability
  prom -.metrics datasource.-> observability
```

The install tier installs the Helm charts (Prometheus, FluentBit
operator, metrics-server, the x509 certificate exporter). The resources tier wires up scrape targets
and collector configuration. The observability add-on attaches
Grafana on top of Prometheus and routes FluentBit's output to a log
store.

## Recipes

### Metrics only

```yaml
flux:
  - name: telemetry
    install:
      components: [prometheus, prometheus/flux, x509-exporter, metrics-server]
      timeout: 30m
    resources:
      - components: [prometheus, prometheus/flux]
```

### Logs only

```yaml
flux:
  - name: telemetry
    install:
      components: [fluentbit]
    resources:
      - components:
          - fluentbit
          - fluentbit/containerd
          - fluentbit/kubernetes
          - fluentbit/parser
          - fluentbit/systemd
```

### Metrics + logs (default when both flags are on)

```yaml
flux:
  - name: telemetry
    install:
      components: [prometheus, prometheus/flux, x509-exporter, fluentbit, metrics-server]
    resources:
      - components:
          - prometheus
          - prometheus/flux
          - fluentbit
          - fluentbit/containerd
          - fluentbit/kubernetes
          - fluentbit/parser
          - fluentbit/systemd
          - fluentbit/prometheus
```

### Elasticsearch-mode (filebeat replaces FluentBit)

When `observability.logs_driver == 'elasticsearch'`, the
addon-observability facet declares `strategy: replace` on its own
`telemetry` system entry, overriding the whole system as one unit. The
install tier's `prometheus` and `prometheus/flux` components stay.
`fluentbit` is removed and `filebeat` is added.


## Components — `telemetry-install`

### `prometheus`

_Enabled when `telemetry.metrics.enabled: true`._

Helm release of `kube-prometheus-stack` (chart) in `system-telemetry`. Provides Prometheus, Alertmanager, node-exporter, kube-state-metrics. Grafana sub-chart is disabled (Grafana lives in the observability add-on). Chart CRD install is skipped; the prometheus-operator CRDs are vendored under `kustomize/crds/` and applied ahead of the controller via the facet `crds:` section. Prometheus drops `CDIDefaultStorageClassDegraded`, `CDIStorageProfilesIncomplete`, and `CPUThrottlingHigh` for the Mayastor `io-engine` container in `system-csi` before they reach Alertmanager. kube-state-metrics exports the `kubevirt.io/schedulable` node label.

| Variant | Enabled when | Effect |
|---|---|---|
| `flux` | `telemetry.metrics.enabled: true` | Patches the kube-prometheus-stack HelmRelease to scrape Flux controller metrics and enable the bundled Flux dashboards. |
| `gateway-api` | `telemetry.metrics.enabled: true` and `gateway.enabled: true` | Adds kube-state-metrics series for each HTTPRoute (`gatewayapi_httproute_info`) and each parent status a gateway controller wrote on it (`gatewayapi_httproute_parent_info`). |

### `fluentbit`

_Enabled when `telemetry.logs.enabled: true`._

Helm release of the `fluent-operator` chart in `system-telemetry`. Installs the operator and a FluentBit DaemonSet on every node (chart CRD install is skipped). The operator's CRDs are vendored under `kustomize/crds/` and applied via the facet `crds:` section, so an operator teardown can't cascade-delete its CRs. The actual collector configuration ships as the resources-tier `fluentbit-resources` variants.

### `filebeat`

_Enabled when `observability.logs_driver == 'elasticsearch'` (telemetry-install is replaced)._

Helm release of Elastic's Filebeat chart, used instead of FluentBit when Elasticsearch is the log driver. Wired by the `addon-observability` facet's `strategy: replace` override of telemetry-install.

### `metrics-server`

_Enabled when `telemetry.metrics.enabled: true` AND `telemetry.metrics_server_enabled: true`._

Helm release of `metrics-server` for `kubectl top` and HPA. Some platforms (EKS / AKS) ship a managed metrics-server; gate this off when one is already present.

| Variant | Enabled when | Effect |
|---|---|---|
| `skip-tls` | default (when metrics-server is enabled in a cluster with selfsigned kubelet certs) | Patches the metrics-server Deployment to add `--kubelet-insecure-tls`. Required on Talos and other distros where kubelet serves cert-manager-issued or selfsigned certs. |

### `x509-exporter`

_Enabled when `telemetry.metrics.enabled: true`._

Helm release of `x509-certificate-exporter`. It reads the `tls.crt` and `ca.crt` keys of every `kubernetes.io/tls` Secret and exports each certificate's expiry. The `ca.crt` keys cover the cluster CA. The `x509` alerts in `telemetry-resources` warn 30 days before expiry and page 7 days before.

## Components — `telemetry-resources`

### `prometheus-resources`

_Enabled when `telemetry.metrics.enabled: true`._

Reserved anchor component for prometheus-adjacent resources; currently empty by itself. ServiceMonitors and PrometheusRules live in its variants below.

| Variant | Enabled when | Effect |
|---|---|---|
| `flux` | `telemetry.metrics.enabled: true` | ServiceMonitor and PodMonitor for Flux controllers. |
| `alerts` | `telemetry.alerts.enabled: true` (default) and `telemetry.metrics.enabled: true` | Bundle of PrometheusRule alerting rules, curated from samber/awesome-prometheus-alerts and official project docs, one system per sub-component (currently `node`, `prometheus`, `coredns`, `cert-manager`, `x509`, `flux`, `gateway-api`, `envoy`, `identity`, `database`, `postgres-exporter`, `mqtt`, `object-store`; more land incrementally). Deliberately supplemental to kube-prometheus-stack's own defaultRules where those already cover a system well -- not a wholesale replacement. The `gateway-api` alert is enabled by `gateway.enabled: true` and fires when an HTTPRoute has no status from a gateway controller for 5 minutes. Reference the bundle for all always-on systems or an individual system (e.g. `resources/prometheus/alerts/node`) for selective inclusion. |
| `notifications/slack` | `telemetry.alerts.slack.webhook_url` is set and `telemetry.metrics.enabled: true` | AlertmanagerConfig routing alerts matching `telemetry.alerts.slack.severity` (default: warning and critical) to Slack, via `telemetry.alerts.slack.channel`. `telemetry.alerts.slack.routes` replaces those two fields with a list of `{severity, channel, repeat_interval}` entries, each rendered as one sub-route (default repeat interval `4h`) that posts to its own channel through the same webhook. The route matches alerts from every namespace because it lives in `system-telemetry`, beside Alertmanager. Any other AlertmanagerConfig in `system-telemetry` does the same, and one in another namespace matches only alerts from its own namespace. The webhook URL comes from `telemetry.alerts.slack.webhook_url` (sensitive; set via a secret() reference); windsor materializes it into the `alertmanager-notification-slack` Secret (key `url`) in `system-telemetry` through the telemetry system's secrets block. Additional drivers (PagerDuty, etc.) land as their own `telemetry.alerts.<driver>` field and sibling component when built. |
| `notifications/heartbeat` | `telemetry.alerts.heartbeat.url` is set and `telemetry.metrics.enabled: true` | AlertmanagerConfig routing the `Watchdog` alert to a webhook every minute with `sendResolved: false`, for an external dead man's switch. The URL comes from `telemetry.alerts.heartbeat.url` (sensitive; set via a secret() reference); windsor materializes it into the `alertmanager-notification-heartbeat` Secret (key `url`) in `system-telemetry` through the telemetry system's secrets block. |

### `fluentbit-resources`

_Enabled when `telemetry.logs.enabled: true`._

`ClusterFluentBitConfig` + `ClusterOutput` (no-op by default; outputs are added by `addon-observability` based on `logs_driver`). Establishes the base FluentBit pipeline.

| Variant | Enabled when | Effect |
|---|---|---|
| `containerd` | `telemetry.logs.enabled: true` | `ClusterInput` reading containerd logs from `/var/log/containers/*.log` with the multiline-parser configuration for containerd's CRI log format. |
| `kubernetes` | `telemetry.logs.enabled: true` | `ClusterFilter` enriching log records with Kubernetes metadata (Pod / Namespace / Container labels) from the kubelet API. |
| `parser` | `telemetry.logs.enabled: true` | Base parser definitions (JSON, logfmt) plus optional sub-overlays for `service-name`, `logfmt`, `grpc` that opt-in additional structured-log formats. |
| `systemd` | `telemetry.logs.enabled: true` | `ClusterInput` reading systemd journal entries. Captures node-level events that don't reach the containerd log path. |
| `prometheus` | `telemetry.logs.enabled: true` AND `telemetry.metrics.enabled: true` | ServiceMonitor for FluentBit's metrics endpoint. |
| `fluentd` | `telemetry.logs.driver == 'fluentd'` | `ClusterOutput` shipping records to the central FluentD aggregator in `system-observability`. Activates when the observability add-on is in fluentd mode. |

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|


## See also

- [contexts/_template/facets/platform-base.yaml](../../contexts/_template/facets/platform-base.yaml) for the canonical `telemetry` system wiring.
- [contexts/_template/facets/addon-observability.yaml](../../contexts/_template/facets/addon-observability.yaml) for the Elasticsearch override (replaces the `telemetry` system's install tier with filebeat).
- Related add-ons: [observability](../observability/) (Grafana / log store downstream of telemetry), [policy](../policy/) (admission policies apply to system-telemetry pods).
