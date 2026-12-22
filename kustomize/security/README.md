---
title: Security
description: Falco runtime threat detection that matches kernel events on every node against rules and logs each match as JSON.
---

Falco runs on every node, including control plane nodes, and matches system
calls from all containers against its default rules. Each match is one JSON
line on the Falco container's stdout, which the Fluent Bit pipeline ships
with the other pod logs. Falco only detects. It does not block or respond.

## Architecture

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph ns[system-security]
    ds[DaemonSet falco<br/>modern_ebpf]
    svc[Service falco-metrics<br/>:8765]
    sm[ServiceMonitor falco]
    rule[PrometheusRule falco-alerts]
  end

  subgraph node[Each node]
    kernel[Kernel events]
    runtime[containerd socket]
  end

  subgraph tel[system-telemetry]
    fb[Fluent Bit]
    prom[Prometheus]
    am[Alertmanager]
  end

  flux ==> ds
  kernel --> ds
  runtime -->|container metadata| ds
  ds -->|JSON on stdout| fb
  svc --> ds
  sm -.selects.-> svc
  prom -->|scrapes| sm
  prom -->|evaluates| rule
  prom --> am
```

The `modern_ebpf` driver ships inside the Falco binary, so no kernel module
is built or loaded and no driver-loader init container runs. The container
runs with `driver.modernEbpf.leastPrivileged: true`: it adds the `BPF`,
`SYS_RESOURCE`, `PERFMON`, and `SYS_PTRACE` capabilities and is not
privileged. The namespace carries `privileged` Pod Security labels because
the pod mounts host paths.

The image supplies the default rules and the `container` plugin, so the
chart's `falcoctl` artifact install and follow are off and nothing is
downloaded at runtime.

## Alerts

With `telemetry.metrics.enabled` and `telemetry.alerts.enabled`, a
ServiceMonitor scrapes `falcosecurity_falco_rules_matches_total` and the
`FalcoHighPriorityRule` alert fires when a rule at Critical priority or
higher matches in a 5-minute window. The metric labels a rule's priority as
a syslog level (`0` Emergency to `7` Debug), and the alert matches `0` to `3`.
Matches at lower priorities appear in the logs only.

## Rule exceptions

The default rules produce no steady alerts on a healthy cluster apart from
`Contact K8S API Server From Container`. Three workloads that read from the
Kubernetes API are excepted from that rule, by namespace and process name:

| Namespace | Process |
|---|---|
| `system-telemetry` | `fluent-bit` |
| `system-pki-trust` | `trust-manager` |
| `system-dns` | `external-dns` |

## Platforms

Falco needs a kernel with BTF and the eBPF features the `modern_ebpf` driver
loads, and Falco 0.45.1 or later for Talos 1.14. Checked on a Talos 1.13
node with kernel 6.8 in a Colima Docker workstation: the probe loads, a read
of `/etc/shadow` in a pod produces a `Read sensitive file untrusted` line,
and the pod stays at zero restarts.

- A node with Secure Boot enabled boots with `lockdown=confidentiality`,
  which blocks the eBPF probe. Falco loads only on nodes that boot with
  `lockdown=integrity` or no lockdown. Windsor sets no kernel lockdown
  argument.
- On the Docker workstation the node shares the VM kernel, so Falco also
  sees processes in other containers on that VM.
- The `openat` and `openat2` time-of-check mitigation programs do not attach
  on the Colima kernel. Falco logs a warning and detection continues.

## Recipes

### Enable runtime detection

```yaml
security:
  runtime:
    enabled: true
```

### Read the alerts

```bash
windsor exec -- kubectl logs -n system-security ds/falco
```
