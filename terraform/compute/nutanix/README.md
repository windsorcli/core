---
title: Nutanix
description: Talos VMs on Nutanix AHV.
---

VM substrate for Talos clusters on a Nutanix AHV cluster, through the v3 API of
Prism Central. The cluster downloads the stock Talos `metal-amd64.iso` from
`image_url`, which defaults to the GitHub release of `talos_version`. Each VM
boots UEFI with the ISO on a SATA CD-ROM, an empty SCSI install disk first in the
boot order, and one NIC on the subnet. Talos boots into maintenance mode while the
disk is empty, and the `cluster/talos` module applies each node's machine config
over the Talos API. Talos then installs to the disk. Nodes take their addresses
from the DHCP server of the subnet.

## Credentials

The `nutanix/nutanix` provider reads environment variables, which do not appear in
the Inputs table below. Set them before `plan` and `apply`:

| Variable | Required | Description |
|----------|:--------:|-------------|
| `NUTANIX_ENDPOINT` | yes | Address of Prism Central, not Prism Element |
| `NUTANIX_PORT` | no | Prism Central port, `9440` by default |
| `NUTANIX_USERNAME` | yes | Prism Central user |
| `NUTANIX_PASSWORD` | yes | That user's password |
| `NUTANIX_INSECURE` | no | `true` to skip TLS verification (self-signed certificate) |

## ISO download

The cluster downloads the ISO with the `curl` of its controller VMs. Some
clusters cap TLS at 1.2, so `image_url` MUST serve TLS 1.2. A site without internet
access sets `image_url` to a local mirror.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_nutanix"></a> [nutanix](#requirement\_nutanix) | 2.5.1 |
| <a name="requirement_time"></a> [time](#requirement\_time) | 0.14.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_nutanix"></a> [nutanix](#provider\_nutanix) | 2.5.1 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |
| <a name="provider_time"></a> [time](#provider\_time) | 0.14.2 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [nutanix_image.talos](https://registry.terraform.io/providers/nutanix/nutanix/2.5.1/docs/resources/image) | resource |
| [nutanix_virtual_machine.instances](https://registry.terraform.io/providers/nutanix/nutanix/2.5.1/docs/resources/virtual_machine) | resource |
| [terraform_data.guest_addresses](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [time_sleep.guest_ipv4](https://registry.terraform.io/providers/hashicorp/time/0.14.2/docs/resources/sleep) | resource |
| [nutanix_cluster.this](https://registry.terraform.io/providers/nutanix/nutanix/2.5.1/docs/data-sources/cluster) | data source |
| [nutanix_subnet.this](https://registry.terraform.io/providers/nutanix/nutanix/2.5.1/docs/data-sources/subnet) | data source |
| [nutanix_virtual_machine.guest](https://registry.terraform.io/providers/nutanix/nutanix/2.5.1/docs/data-sources/virtual_machine) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_cluster_name"></a> [cluster\_name](#input\_cluster\_name) | Name of the Prism Element cluster that hosts the VMs. | `string` | n/a | yes |
| <a name="input_context"></a> [context](#input\_context) | The windsor context id for this deployment. Typically set implicitly via TF\_VAR\_context; no need to pass in facet inputs. | `string` | `""` | no |
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | The windsor context id for this deployment. Alias for var.context. Typically set implicitly via TF\_VAR\_context; no need to pass in facet inputs. | `string` | `""` | no |
| <a name="input_image_url"></a> [image\_url](#input\_image\_url) | URL the cluster downloads the Talos metal ISO from. Null uses the GitHub release of talos\_version. The URL must serve TLS 1.2. | `string` | `null` | no |
| <a name="input_instances"></a> [instances](#input\_instances) | List of VM definitions. memory and root\_disk\_size are in GiB. mac\_address fixes the NIC MAC so a DHCP server can reserve its address. | <pre>list(object({<br/>    name           = string<br/>    role           = string<br/>    cpu            = optional(number, 4)<br/>    memory         = optional(number, 8)<br/>    root_disk_size = optional(number, 30)<br/>    mac_address    = optional(string)<br/>    notes          = optional(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_ip_wait_duration"></a> [ip\_wait\_duration](#input\_ip\_wait\_duration) | How long to wait after VM creation before reading the guest DHCP addresses. | `string` | `"90s"` | no |
| <a name="input_name_suffix"></a> [name\_suffix](#input\_name\_suffix) | Suffix appended to every VM and image name so several contexts can share one cluster. | `string` | `""` | no |
| <a name="input_nic_model"></a> [nic\_model](#input\_nic\_model) | NIC model of each VM, such as VIRTIO or E1000. | `string` | `"VIRTIO"` | no |
| <a name="input_subnet_name"></a> [subnet\_name](#input\_subnet\_name) | Name of the subnet the VM NICs attach to. | `string` | n/a | yes |
| <a name="input_talos_version"></a> [talos\_version](#input\_talos\_version) | Talos version without the leading v (e.g. 1.14.7). Selects the metal ISO release. | `string` | n/a | yes |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_controlplanes"></a> [controlplanes](#output\_controlplanes) | Controlplane VMs formatted for cluster/talos (hostname, endpoint, node, config\_patches) |
| <a name="output_instances"></a> [instances](#output\_instances) | Flat list of all VMs. Generic shape (name, hostname, ipv4, ipv6, status, type, image, role, instance\_id) matching compute/proxmox and compute/hyperv |
| <a name="output_network_name"></a> [network\_name](#output\_network\_name) | Subnet the VMs are attached to |
| <a name="output_workers"></a> [workers](#output\_workers) | Worker VMs formatted for cluster/talos (hostname, endpoint, node, config\_patches) |
<!-- END_TF_DOCS -->
