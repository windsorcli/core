---
title: Cilium
description: Installs Cilium with a Job in the cluster before Flux.
---

Installs Cilium before Flux exists, because pods have no network without
it. The module creates the Job `kube-system/cilium-install`, which runs
Helm in the cluster. Flux adopts the release through `kustomize/cni/` and
makes every later change.

When the install fails, Terraform says only that the Job failed. Read the
reason in the `Message` field and the events of the pod:

```sh
windsor exec -- kubectl describe pod --namespace kube-system --selector app=cilium-install
```

Then correct the cause and run `windsor apply`. The next Job repairs the
release. `Message` holds the end of the log. The full log needs a kubelet
with a serving certificate. On Talos, a pod approves that certificate, and
the pod needs Cilium. On a cluster where Cilium works, read the log with:

```sh
windsor exec -- kubectl logs --namespace kube-system job/cilium-install
```

The Job exits without a change when the `HelmRelease` of Cilium exists or
when Cilium works. Its ServiceAccount has cluster-admin rights and stays
in `kube-system` after the install. A destroy of the module deletes the
Job and leaves Cilium in the cluster.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_helm"></a> [helm](#requirement\_helm) | 3.3.0 |
| <a name="requirement_kubernetes"></a> [kubernetes](#requirement\_kubernetes) | 3.6.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_kubernetes"></a> [kubernetes](#provider\_kubernetes) | 3.6.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [kubernetes_cluster_role_binding_v1.install](https://registry.terraform.io/providers/hashicorp/kubernetes/3.6.0/docs/resources/cluster_role_binding_v1) | resource |
| [kubernetes_config_map_v1.install](https://registry.terraform.io/providers/hashicorp/kubernetes/3.6.0/docs/resources/config_map_v1) | resource |
| [kubernetes_job_v1.install](https://registry.terraform.io/providers/hashicorp/kubernetes/3.6.0/docs/resources/job_v1) | resource |
| [kubernetes_secret_v1.install](https://registry.terraform.io/providers/hashicorp/kubernetes/3.6.0/docs/resources/secret_v1) | resource |
| [kubernetes_service_account_v1.install](https://registry.terraform.io/providers/hashicorp/kubernetes/3.6.0/docs/resources/service_account_v1) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_cgroup_auto_mount"></a> [cgroup\_auto\_mount](#input\_cgroup\_auto\_mount) | Let Cilium mount the cgroup2 fs at startup (chart default). Set to false on systems that mount cgroups during init (Talos, most systemd-based distros on recent kernels) so Cilium uses the pre-mounted path instead of racing to mount its own. | `bool` | `true` | no |
| <a name="input_chart_registry_ca"></a> [chart\_registry\_ca](#input\_chart\_registry\_ca) | PEM bundle of the CAs that sign the chart registry certificate. The install Job trusts them and the public CAs. | `string` | `""` | no |
| <a name="input_chart_registry_password"></a> [chart\_registry\_password](#input\_chart\_registry\_password) | Password for chart\_registry\_username. | `string` | `""` | no |
| <a name="input_chart_registry_plain_http"></a> [chart\_registry\_plain\_http](#input\_chart\_registry\_plain\_http) | Read an oci:// chart\_repository over plain HTTP. | `bool` | `false` | no |
| <a name="input_chart_registry_username"></a> [chart\_registry\_username](#input\_chart\_registry\_username) | Username for an oci:// chart\_repository. Empty means no login. | `string` | `""` | no |
| <a name="input_chart_repository"></a> [chart\_repository](#input\_chart\_repository) | Helm repository the Cilium chart is read from. Accepts an oci:// registry address such as oci://registry.example.com/charts or a web address such as https://helm.cilium.io. The chart name stays cilium. | `string` | `"oci://quay.io/cilium/charts"` | no |
| <a name="input_cilium_version"></a> [cilium\_version](#input\_cilium\_version) | Version of the Cilium Helm chart to install. | `string` | `"1.20.6"` | no |
| <a name="input_control_plane_only"></a> [control\_plane\_only](#input\_control\_plane\_only) | Run the install Job on a node with the node-role.kubernetes.io/control-plane label. | `bool` | `false` | no |
| <a name="input_helm_image"></a> [helm\_image](#input\_helm\_image) | Image for the Job that installs the chart. It must provide helm, kubectl, jq, and sh, and with chart\_registry\_ca also /etc/ssl/certs/ca-certificates.crt. | `string` | `"ghcr.io/windsorcli/utils:1.37.4-r1@sha256:d19a38b1f6e539fe6ca601b3880eb714a0843b8abf1ee7c06b3a2fef4a20f9a8"` | no |
| <a name="input_image_registry"></a> [image\_registry](#input\_image\_registry) | Registry path the Cilium images are pulled from, without a scheme or trailing slash (e.g. registry.example.com/cilium). The agent, operator, envoy, and certgen images are read from <image\_registry>/<image>. | `string` | `"quay.io/cilium"` | no |
| <a name="input_image_tags"></a> [image\_tags](#input\_image\_tags) | Tag of each Cilium image the bootstrap install pulls, with its digest. Each tag MUST match the Flux HelmRelease. | <pre>object({<br/>    cilium   = string<br/>    operator = string<br/>    envoy    = string<br/>    certgen  = string<br/>  })</pre> | n/a | yes |
| <a name="input_ipam_mode"></a> [ipam\_mode](#input\_ipam\_mode) | Cilium IPAM mode. 'kubernetes' uses node CIDR ranges (default, works for Talos). 'eni' uses AWS ENI-based allocation for EKS native networking. | `string` | `"kubernetes"` | no |
| <a name="input_k8s_service_host"></a> [k8s\_service\_host](#input\_k8s\_service\_host) | API server host Cilium and the install Job reach before the eBPF service rules are active. Required when kube\_proxy\_replacement is true. | `string` | `""` | no |
| <a name="input_k8s_service_port"></a> [k8s\_service\_port](#input\_k8s\_service\_port) | API server port for k8s\_service\_host. | `number` | `6443` | no |
| <a name="input_kube_proxy_replacement"></a> [kube\_proxy\_replacement](#input\_kube\_proxy\_replacement) | Replace kube-proxy with Cilium's eBPF implementation. Requires k8s\_service\_host to be set. Recommended for Talos. | `bool` | `true` | no |
| <a name="input_operator_replicas"></a> [operator\_replicas](#input\_operator\_replicas) | Cilium operator replica count. Keep aligned with the Flux-managed HelmRelease so re-runs of this bootstrap don't scale the deployment up or down between Flux reconciles. 1 on physically single-node clusters (operator binds a hostPort, so two replicas can't co-schedule); 2 elsewhere for controller redundancy. | `number` | `2` | no |
| <a name="input_privileged"></a> [privileged](#input\_privileged) | Run the Cilium agent as a privileged container (chart default). Set to false on systems that forbid privileged pods (Talos, hardened distros); the agent will run with an explicit set of Linux capabilities instead. | `bool` | `true` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->