---
title: CNI
description: Out-of-band Cilium bootstrap for Talos clusters before Flux.
stack_name: CNI
stack_backing: Cilium bootstrap
---

The cni category has one driver, `cilium`, which only runs when
`cluster.driver: talos` and `cluster.cni.driver: cilium`. Managed
clusters bring their own CNI (VPC CNI on EKS, in-box Cilium on AKS),
so this category doesn't run for them. Talos with the default
`flannel` driver also skips it.

The module exists because Talos starts with `kubeProxyReplacement:
true` and no built-in CNI when Cilium is chosen, and Flux can't
reconcile until Pods can network. So this module installs Cilium
directly via Helm against the Talos API. Flux then adopts the running
release through `kustomize/cni/` so day-2 changes flow through GitOps.

## Recipe

```mermaid
flowchart LR
  tf[terraform/cni/cilium]

  subgraph syscni[system-cni namespace]
    hr[HelmRelease cilium]
  end

  subgraph kubesys[kube-system namespace]
    cilium[Cilium pods<br/>agent + operator]
  end

  flux[Flux helm-controller]
  kCni[kustomize/cni/]

  tf -.installs via Talos API.-> hr
  hr --> cilium
  flux ==adopts==> hr
  kCni --> flux
```

```yaml
platform: metal     # or hyperv, proxmox, incus, docker
cluster:
  driver: talos
  cni:
    driver: cilium
```

There's no `cilium` block at the schema level; the only knob is the
driver selector. The tunables (operator replica count, Hubble
settings, LBIPAM ranges) flow through the `kustomize/cni/`
substitutions rather than through this module.

## Operations

If the module runs but Cilium pods crash on Talos, the `cilium/talos`
kustomize component (the capabilities patch) hasn't been applied yet.
The terraform module only installs the base release; Talos-specific
patches live in `kustomize/cni/cilium/talos/`.

The module sets the chart version and values only when it creates the
release. To change them on a running cluster, change the HelmRelease in
`kustomize/cni/`.

If `terraform plan` fails with `Unable to locate chart`, the release
records a chart version with a digest suffix, such as
`1.20.5+873a782bf106`. Blueprint v0.9.0 causes this. Upgrade the
cluster to v0.9.2 first.

A change to any other argument of the release, such as
`chart_repository`, still makes Terraform update it. That update sends
the values in Terraform state, so on a cluster that Flux has upgraded,
the agents run the earlier images until Flux reconciles
`HelmRelease/cilium`.

An apply on a release in the `failed` state has the same effect and
exits with `Provider produced inconsistent result after apply`. Fix
`HelmRelease/cilium` before you run `windsor apply`.

Leaving `cluster.cni.driver` unset (or `flannel`) skips this module
entirely. Flannel is the Talos built-in and needs no bootstrap.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [cilium](cilium/) — Out-of-band Cilium bootstrap for Talos clusters.
<!-- END_TERRAFORM_MODULES -->

## See also

- [../../kustomize/cni/](../../kustomize/cni/) for the adopting HelmRelease and the full operational guide for Cilium (substitutions, components, dependencies).
- [../cluster/](../cluster/) for the cluster module that produces the kubeconfig this bootstrap uses.
