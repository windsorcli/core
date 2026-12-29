---
title: Talos Extensions
description: In-place upgrade of Talos nodes to an installer image with system extensions.
---

Upgrades each Talos control-plane and worker node in place to its installer
image. A node upgrades again when its image changes.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_null"></a> [null](#requirement\_null) | 3.3.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_null"></a> [null](#provider\_null) | 3.3.2 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [null_resource.upgrade_controlplane](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [null_resource.upgrade_worker](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [terraform_data.bootstrap_manifests](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_context_path"></a> [context\_path](#input\_context\_path) | The path to the context folder, where kubeconfig and talosconfig are stored | `string` | `""` | no |
| <a name="input_controlplane_images"></a> [controlplane\_images](#input\_controlplane\_images) | Installer images of control planes, by index in controlplanes. | `map(string)` | `{}` | no |
| <a name="input_controlplanes"></a> [controlplanes](#input\_controlplanes) | List of controlplane nodes. | <pre>list(object({<br/>    node = string<br/>  }))</pre> | `[]` | no |
| <a name="input_image"></a> [image](#input\_image) | Installer image for each node with no entry in controlplane\_images or worker\_images. An empty image leaves these nodes as they are. | `string` | `""` | no |
| <a name="input_powercycle_reboot"></a> [powercycle\_reboot](#input\_powercycle\_reboot) | Use a full ACPI power-cycle reboot instead of the default kexec. Needed on platforms where kexec doesn't reliably register as an offline transition (e.g. nested virtualization). | `bool` | `false` | no |
| <a name="input_talos_version"></a> [talos\_version](#input\_talos\_version) | The talos version to deploy. | `string` | n/a | yes |
| <a name="input_worker_images"></a> [worker\_images](#input\_worker\_images) | Installer images of workers, by index in workers. | `map(string)` | `{}` | no |
| <a name="input_workers"></a> [workers](#input\_workers) | List of worker nodes. | <pre>list(object({<br/>    node = string<br/>  }))</pre> | `[]` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->