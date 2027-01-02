---
title: CNI
description: Cilium bootstrap with a Job in the cluster before Flux.
stack_name: CNI
stack_backing: Cilium bootstrap
---

The cni category has one driver, `cilium`, which runs when
`cluster.cni.driver` is `cilium`. That is the default on Talos, except
on Hyper-V and Docker Desktop, where it is `flannel`. EKS keeps the VPC
CNI unless you set the driver. AKS and GKE use the Cilium of the
provider, so this category doesn't run for them.

Talos starts with no CNI when Cilium is chosen, and Flux can't
reconcile until pods can network. This module therefore creates a Job
on the host network that installs the Cilium chart with Helm. Flux then
adopts the running release through `kustomize/cni/`, so day-2 changes
flow through GitOps.

## Recipe

```mermaid
flowchart LR
  tf[terraform/cni/cilium]

  subgraph syscni[system-cni namespace]
    hr[HelmRelease cilium]
  end

  subgraph kubesys[kube-system namespace]
    job[Job cilium-install]
    cilium[Cilium pods<br/>agent + operator]
  end

  flux[Flux helm-controller]
  kCni[kustomize/cni/]

  tf --> job
  job -.helm install.-> cilium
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

When the install fails, Terraform says only that the Job failed. Read the
reason in the `Message` field and the events of the pod, correct the cause,
and run `windsor apply` again:

```sh
windsor exec -- kubectl describe pod --namespace kube-system --selector app=cilium-install
```

`kubectl logs --namespace kube-system job/cilium-install` prints the full
log. On Talos, it works only after Cilium runs, because a pod approves the
serving certificate of the kubelet.

The Job sets the chart version and values only at the first install. It
changes nothing when `HelmRelease/cilium` exists or when Cilium works, so a
new chart version in Terraform replaces the Job and leaves Cilium alone. To
change Cilium on a running cluster, change the HelmRelease in
`kustomize/cni/`.

The Job reads the chart from `charts.registry` or from the `*` entry in
`registries`, with the login of that entry and the CAs in
`pki.trusted_cas`. The registry needs the chart only for the install. A
later plan or destroy does not read it.

A full `windsor destroy` uninstalls Cilium, because Flux uninstalls the
release of a deleted HelmRelease. `windsor destroy terraform cni` deletes
only the Job and leaves Cilium in the cluster.

Setting `cluster.cni.driver` to `flannel` skips this module. Flannel is
the Talos built-in and needs no bootstrap.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [cilium](cilium/) — Installs Cilium with a Job in the cluster before Flux.
<!-- END_TERRAFORM_MODULES -->

## See also

- [../../kustomize/cni/](../../kustomize/cni/) for the adopting HelmRelease and the full operational guide for Cilium (substitutions, components, dependencies).
- [../cluster/](../cluster/) for the cluster module that produces the kubeconfig this bootstrap uses.
