---
title: CNI
description: Cilium bootstrap for EKS clusters before Flux.
stack_name: CNI
stack_backing: Cilium bootstrap
---

The cni category has one driver, `cilium`, which runs when
`cluster.driver: eks` and `cluster.cni.driver: cilium`. Talos clusters
skip it because Talos creates Cilium from an inline manifest in the
machine config.

Flux can't reconcile until Pods can network, so this module installs
Cilium with Helm before Flux starts. Flux then adopts the running
release through `kustomize/cni/` and applies later changes.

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

  tf -.installs.-> cilium
  hr --> cilium
  flux ==adopts==> hr
  kCni --> flux
```

```yaml
platform: aws
cluster:
  driver: eks
  cni:
    driver: cilium
```

There's no `cilium` block at the schema level; the only knob is the
driver selector. The tunables (operator replica count, Hubble
settings, LBIPAM ranges) flow through the `kustomize/cni/`
substitutions rather than through this module.

## Operations

If `windsor apply` flaps Cilium replica counts, the
Terraform-installed release and the Flux-adopted HelmRelease are
computing `operator_replicas` from different sources. Both MUST
derive from `topology`.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [cilium](cilium/) — Cilium bootstrap for EKS clusters.
<!-- END_TERRAFORM_MODULES -->

## See also

- [../../kustomize/cni/](../../kustomize/cni/) for the adopting HelmRelease and the full operational guide for Cilium (substitutions, components, dependencies).
- [../cluster/](../cluster/) for the cluster module that produces the kubeconfig this bootstrap uses.
