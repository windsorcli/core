---
title: Observability
description: Grafana dashboards and the cluster's log store (stdout, Quickwit, or Elasticsearch + Kibana).
---

The dashboards-and-logs layer. Its two halves, dashboards and the log
store, are enabled independently.

Dashboards run on Grafana with a Prometheus datasource and per-add-on
dashboards. Set `observability.dashboards: grafana`.

The log store ships records via fluentd to one of three back-ends:
`stdout` (dev), `quickwit` (production default), or `elasticsearch` +
`kibana` (when ES is already the team's standard). Set
`observability.logs_driver` to choose.

The metric pipeline (Prometheus, fluent-bit) lives in the `telemetry`
add-on. This add-on assumes telemetry-install is already producing
metrics and shipping logs to fluentd's input.

## Recipes

Everything runs in `system-observability`. fluentd is the universal log
shipper; `logs_driver` selects which output component and back-end Helm
release run alongside it. With the observability addon disabled, fluentd ships to stdout.

### Grafana dashboards only (no log store)

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemobs[system-observability]
    hr[HelmRelease grafana]
    grafana[grafana StatefulSet<br/>+ dashboard ConfigMaps]
  end

  prom[(Prometheus<br/>telemetry add-on)]
  gateway[Cluster Gateway]

  flux ==> hr --> grafana
  prom -.datasource.-> grafana
  gateway --> grafana
```

```yaml
- name: observability
  dependsOn: [telemetry-install]
  install:
    components:
      - grafana
      - grafana/prometheus
    timeout: 15m
    substitutions:
      private_domain: example.com
  resources:
    - components:
        - grafana/dashboards/node
        - grafana/dashboards/kubernetes
        - grafana/dashboards/flux
        - grafana/dashboards/cert-manager
        - grafana/dashboards/fluent-bit
        - grafana/dashboards/fluentd
      substitutions:
        timezone: utc
        date_full: YYYY-MM-DD HH:mm:ss
        date_interval_second: HH:mm:ss
        date_interval_minute: HH:mm
        date_interval_hour: MM/DD HH:mm
        date_interval_day: MM/DD
```

### Add Quickwit as the log store

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemobs[system-observability]
    fluentd[fluentd DaemonSet]
    hr[HelmRelease quickwit]
    quickwit[quickwit indexer + searcher]
  end

  objstore[(object-store)]

  flux ==> hr --> quickwit
  fluentd -.logs.-> quickwit
  quickwit -.indices.-> objstore
```

```yaml
- name: observability
  dependsOn: [csi]
  install:
    components:
      - quickwit
      - quickwit/pvc
      - quickwit/prometheus
      - grafana/quickwit
    substitutions:
      logs_retention: 7 days
      logs_volume_size: 10Gi
  resources:
    - dependsOn: [telemetry-resources]
      components:
        - fluentd/outputs/quickwit
        - grafana/dashboards/logs/quickwit
```

The production default: a search-optimized store backed by object
storage, with a Grafana datasource and logs dashboard wired in.

### Elasticsearch + Kibana log store

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemobs[system-observability]
    fluentd[fluentd DaemonSet]
    hr[HelmRelease elasticsearch]
    es[elasticsearch StatefulSet]
    kibana[kibana Deployment]
  end

  gateway[Cluster Gateway]

  flux ==> hr --> es
  fluentd -.logs.-> es
  kibana --> es
  gateway --> kibana
```

```yaml
- name: observability
  dependsOn: [csi]
  install:
    components:
      - elasticsearch
      - kibana
  resources:
    - dependsOn: [gateway-resources]
      components:
        - kibana/gateway
      substitutions:
        private_domain: example.com
```

For teams already standardized on Elasticsearch: fluentd ships to ES
and Kibana is exposed through the cluster Gateway.


## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `grafana_gateway_name` | `grafana/gateway` is enabled | Gateway the Grafana HTTPRoute attaches to: the private route target, which is always `internal`. |
| `grafana_domain` | `grafana/gateway` is enabled | Hostname suffix for the Grafana HTTPRoute (`grafana.${grafana_domain}`), the private route target's domain. |
| `kibana_gateway_name` | `kibana/gateway` is enabled | Gateway the Kibana HTTPRoute attaches to: the private route target, which is always `internal`. |
| `kibana_domain` | `kibana/gateway` is enabled | Hostname suffix for the Kibana HTTPRoute (`kibana.${kibana_domain}`), the private route target's domain. |
| `timezone` | `grafana` is enabled | Grafana display timezone. Sourced from the top-level `timezone` config; defaults to `utc` when unset. |
| `date_full` | `grafana` is enabled | Grafana full date format. Derived from `time_format` (`12h` switches to 12-hour clock); falls back to `YYYY-MM-DD HH:mm:ss`. |
| `date_interval_second` | `grafana` is enabled | Grafana second-granularity timestamp format on time series; tracks `time_format`. |
| `date_interval_minute` | `grafana` is enabled | Grafana minute-granularity timestamp format. |
| `date_interval_hour` | `grafana` is enabled | Grafana hour-granularity timestamp format. |
| `date_interval_day` | `grafana` is enabled | Grafana day-granularity timestamp format. |
| `logs_retention` | `quickwit` is enabled | Age at which the Quickwit logs-cluster index expires splits. Sourced from `observability.logs_retention`; defaults to `7 days`. |
| `logs_volume_size` | `quickwit/pvc` is enabled | Size of the `quickwit-indexes` volume. Sourced from `observability.logs_volume_size`; defaults to `10Gi`. |

## Components

### `grafana`

_Enabled when `observability.dashboards == 'grafana'`._

Helm release of the Grafana chart in `system-observability`. Provides the Grafana UI, sidecar dashboard loader, and a default Prometheus datasource. Image tag and chart version tracked by Renovate.

Grafana does not download plugins and does not call grafana.com. It uses only the datasources in its own image. The `quickwit` variant mounts the Quickwit datasource from the `ghcr.io/windsorcli/grafana-plugins` image as a read-only image volume. CI builds the image from `images/grafana-plugins/`. Image volumes need Kubernetes 1.36 or later. To change a plugin, edit its version in the Dockerfile, bump the semver in `images/grafana-plugins/VERSION`, and run `task grafana:plugins`. The task downloads each plugin, writes its checksum into the Dockerfile, builds the image with Docker, and sets the image tag and digest in the `quickwit` variant.

| Variant | Enabled when | Effect |
|---|---|---|
| `prometheus` | `observability.dashboards == 'grafana'` | Patches the grafana HelmRelease with the Prometheus datasource URL. Pure HelmRelease patch (install tier); the prometheus-internals dashboards ship separately under `grafana/dashboards/` in the resources tier. |
| `dashboards/*` | varies per dashboard | Per-topic dashboard ConfigMaps loaded by the Grafana sidecar. Always-on: `node`, `kubernetes`, `flux`, `cert-manager`, `fluent-bit`, `fluentd`. Conditional: `cloudnativepg` (when CNPG is the database driver), `postgres-exporter` (when rds is the database driver), `identity` (when identity.driver=keycloak), `longhorn` (when csi=longhorn), `cilium` (when cni=cilium), `envoy` (when gateway.driver=envoy), `logs/quickwit` and `quickwit` (when logs_driver=quickwit). Each ships as a separate component path. |
| `gateway` | `observability.dashboards == 'grafana'` AND `gateway.enabled: true` | HTTPRoute exposing Grafana at `grafana.${grafana_domain}` through `${grafana_gateway_name}`. Skipped on clusters without Gateway API. |
| `dev` | `dev == true` | Patches the grafana HelmRelease to disable persistence and lower resource requests. Used by dev contexts to keep the footprint small. |
| `quickwit` | `observability.dashboards == 'grafana'` AND `logs_driver == 'quickwit'` | Adds the Quickwit datasource to Grafana so logs-explore dashboards can query the quickwit indexer. Pure HelmRelease patch (install tier); the logs dashboard ships separately as `grafana/dashboards/logs/quickwit` in the resources tier. |

### `fluentd`

_Enabled when `telemetry.logs.driver == 'fluentd'`._

Fluentd aggregator (`Fluentd` custom resource, one replica), reconciled by the fluent-operator that `telemetry` installs. Includes a Kyverno policy that restarts the fluentd StatefulSet when a ClusterFilter, ClusterInput, ClusterOutput, or ClusterFluentdConfig changes, since fluent-operator regenerates fluentd's config Secret but never rolls the pod.

### `fluentd/filters/otel`

_Enabled when `telemetry.logs.driver == 'fluentd'`._

Fluentd CRDs that normalize log records into OpenTelemetry severity / body / resource fields before they hit the output.

### `fluentd/filters/log-level/*`

_Enabled when `telemetry.logs.driver == 'fluentd'` AND `log_level != 'trace'`._

One of `info` / `debug` / `warn` filter variants — drops log records below the configured threshold so downstream stores only see what the operator asked for. `trace` skips this component entirely.

### `fluentd/prometheus`

_Enabled when `telemetry.logs.driver == 'fluentd'` AND `telemetry.metrics.enabled: true`._

Patches the fluentd DaemonSet to expose Prometheus metrics and adds a ServiceMonitor in `system-observability`.

### `fluentd/outputs/stdout`

_Enabled when `observability.logs_driver == 'stdout'`, or when `telemetry.logs.driver == 'fluentd'` and no other output is active._

Routes fluentd records to container stdout. No external store. Dev / smoke-test default.

### `fluentd/outputs/quickwit`

_Enabled when `observability.logs_driver == 'quickwit'`._

Routes fluentd records to the quickwit ingest API with batching and retry tuned for the quickwit `0.8.x` chart.

### `quickwit`

_Enabled when `observability.logs_driver == 'quickwit'`._

Helm release of the Quickwit chart in `system-observability`. Search-optimized log store backed by object storage (S3 / Azure Blob / GCS via add-on `object-store`).

| Variant | Enabled when | Effect |
|---|---|---|
| `pvc` | `observability.logs_driver == 'quickwit'` | PVC for the quickwit indexer's staging data. Bound by `csi`'s default StorageClass. |
| `prometheus` | `observability.logs_driver == 'quickwit'` | ServiceMonitor for quickwit metrics. |

The `quickwit` component declares the `logs-cluster` index in the HelmRelease `seed.indexes` with the OTEL logs mapping and a retention policy from `observability.logs_retention` (default `7 days`), and turns off Quickwit's built-in OTLP endpoint and its default indexes. A bootstrap job creates the index or updates it in place on each install and upgrade. Quickwit evaluates retention hourly and expires a split once all of its documents are older than the period. To add an index, append an entry to `seed.indexes`.

The volume needs roughly the daily ingest times the retention days, plus headroom for merges. To measure the daily ingest, run `du -sh /quickwit/qwdata/indexes/logs-cluster` in the indexer pod after a few days of traffic and divide by the days elapsed. `observability.logs_volume_size` can enlarge the volume when the storage class allows expansion, and cannot reduce it.

### `elasticsearch`

_Enabled when `observability.logs_driver == 'elasticsearch'`._

Helm release of the Elastic-published Elasticsearch chart in `system-observability`. Bundles a Certificate (issuer = cluster CA) for TLS between client and the ES cluster.

### `kibana`

_Enabled when `observability.logs_driver == 'elasticsearch'`._

Helm release of the Kibana chart, wired to the elasticsearch service.

| Variant | Enabled when | Effect |
|---|---|---|
| `gateway` | `observability.logs_driver == 'elasticsearch'` AND `gateway.enabled: true` | HTTPRoute exposing Kibana at `kibana.${kibana_domain}` through `${kibana_gateway_name}`. |

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `telemetry-install` | always (grafana, fluentd, and dashboards facets all set it) | Prometheus must be live so Grafana's datasource and fluentd's ServiceMonitor have a scrape target. |
| `telemetry-resources` | any `logs_driver` is selected | Provides the shared resources (FluentBit / FluentD operator CRDs, ClusterFlow base) the log-driver outputs attach to. |
| `csi` | `logs_driver == 'quickwit'` OR `logs_driver == 'elasticsearch'` | Quickwit's staging PVC and Elasticsearch's data PVCs both need a working default StorageClass. |
| `gateway-resources` | `logs_driver == 'elasticsearch'` (always) OR `grafana/gateway` is enabled | HTTPRoutes need the cluster Gateway to be Programmed first. |
| `dns` | `dns.enabled: true` AND `observability.dashboards == 'grafana'` | External DNS records for `grafana.${private_domain}` and `kibana.${private_domain}` are managed by the dns add-on; without it, hostnames don't resolve. |


## See also

- [contexts/_template/facets/addon-observability.yaml](../../contexts/_template/facets/addon-observability.yaml) for the canonical wiring for dashboards and log stores.
- [contexts/_template/facets/platform-base.yaml](../../contexts/_template/facets/platform-base.yaml) for the fluentd base shipper wiring.
- [contexts/_template/facets/option-storage.yaml](../../contexts/_template/facets/option-storage.yaml) for Longhorn dashboard injection.
- [contexts/_template/facets/option-cni.yaml](../../contexts/_template/facets/option-cni.yaml) for Cilium dashboard injection.
- [contexts/_template/facets/addon-database.yaml](../../contexts/_template/facets/addon-database.yaml) for CloudNativePG dashboard injection.
- Related add-ons: [telemetry](../telemetry/), [pki](../pki/), [object-store](../object-store/), [csi](../csi/), [gateway](../gateway/), [dns](../dns/).
