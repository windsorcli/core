---
title: Talos Extensions
description: Talos image build with system extensions.
---

Resolves a Talos installer image carrying the requested system extensions
through the Talos Image Factory, returning a stable schematic ID and the
pinned installer URL. Also drives in-place upgrades of control-plane and
worker nodes when the image changes.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_null"></a> [null](#requirement\_null) | 3.3.2 |
| <a name="requirement_talos"></a> [talos](#requirement\_talos) | 0.11.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_null"></a> [null](#provider\_null) | 3.3.2 |
| <a name="provider_talos"></a> [talos](#provider\_talos) | 0.11.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [null_resource.upgrade_controlplane](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [null_resource.upgrade_worker](https://registry.terraform.io/providers/hashicorp/null/3.3.2/docs/resources/resource) | resource |
| [talos_image_factory_schematic.node](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/image_factory_schematic) | resource |
| [talos_image_factory_schematic.overlay](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/image_factory_schematic) | resource |
| [talos_image_factory_schematic.this](https://registry.terraform.io/providers/siderolabs/talos/0.11.0/docs/resources/image_factory_schematic) | resource |
| [terraform_data.bootstrap_manifests](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_base_extensions"></a> [base\_extensions](#input\_base\_extensions) | Talos Image Factory extension names the schematic always holds. They do not trigger an upgrade on their own. | `list(string)` | `[]` | no |
| <a name="input_context_path"></a> [context\_path](#input\_context\_path) | The path to the context folder, where kubeconfig and talosconfig are stored | `string` | `""` | no |
| <a name="input_controlplane_extensions"></a> [controlplane\_extensions](#input\_controlplane\_extensions) | Extension names for each control plane, by index in var.controlplanes. Each list joins that node's extensions. | `list(list(string))` | `[]` | no |
| <a name="input_controlplanes"></a> [controlplanes](#input\_controlplanes) | List of controlplane nodes to upgrade. Only node is required. A node's overlay adds its board overlay to the extensions schematic. A node's install\_image replaces the extensions installer and MUST carry the extensions. A node's platform replaces var.platform. A node's extensions join var.extensions in that node's schematic. | <pre>list(object({<br/>    node          = string<br/>    endpoint      = optional(string)<br/>    install_image = optional(string)<br/>    platform      = optional(string)<br/>    extensions    = optional(list(string), [])<br/>    overlay = optional(object({<br/>      name  = string<br/>      image = string<br/>    }))<br/>  }))</pre> | `[]` | no |
| <a name="input_extensions"></a> [extensions](#input\_extensions) | Talos Image Factory extension names to install (e.g. ["siderolabs/iscsi-tools"]). | `list(string)` | `[]` | no |
| <a name="input_platform"></a> [platform](#input\_platform) | Talos platform of the nodes, which picks the Image Factory installer for a node without an overlay or install\_image. | `string` | `"metal"` | no |
| <a name="input_powercycle_reboot"></a> [powercycle\_reboot](#input\_powercycle\_reboot) | Use a full ACPI power-cycle reboot instead of the default kexec. Needed on platforms where kexec doesn't reliably register as an offline transition (e.g. nested virtualization). | `bool` | `false` | no |
| <a name="input_talos_version"></a> [talos\_version](#input\_talos\_version) | The talos version to deploy. | `string` | n/a | yes |
| <a name="input_worker_extensions"></a> [worker\_extensions](#input\_worker\_extensions) | Extension names for each worker, by index in var.workers. Each list joins that node's extensions. | `list(list(string))` | `[]` | no |
| <a name="input_workers"></a> [workers](#input\_workers) | List of worker nodes to upgrade. Only node is required. A node's overlay adds its board overlay to the extensions schematic. A node's install\_image replaces the extensions installer and MUST carry the extensions. A node's platform replaces var.platform. A node's extensions join var.extensions in that node's schematic. | <pre>list(object({<br/>    node          = string<br/>    endpoint      = optional(string)<br/>    install_image = optional(string)<br/>    platform      = optional(string)<br/>    extensions    = optional(list(string), [])<br/>    overlay = optional(object({<br/>      name  = string<br/>      image = string<br/>    }))<br/>  }))</pre> | `[]` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->