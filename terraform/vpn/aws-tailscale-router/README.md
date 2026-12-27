---
title: aws-tailscale-router
description: Tailscale subnet routers in the private subnets of an AWS VPC.
---

The module launches one router in each subnet of `subnet_ids`. Every router
advertises `advertise_routes` and joins the tailnet with the module's IAM role
through workload identity federation, so no auth key reaches the instance or the
Terraform state. The `platform-aws` facet adds the module when `vpn.driver` is
`tailscale`. See [Private cluster API](../../../docs/guides/private-api.md) for
the operator steps.

## Prerequisites

- The AWS account MUST have outbound web identity federation enabled.
- The OAuth client MUST have write access to Devices Core, Auth Keys, and
  Federated Identities, and MUST own the tags in `tags`.
- The tailnet policy MUST approve `advertise_routes` for those tags.
- The subnets MUST have outbound internet access.

## Behavior

The apply waits up to 10 minutes for each router to appear in the tailnet. The
router installs Tailscale from `pkgs.tailscale.com` on first boot. A change to
the user data replaces the instances, new ones first. A newer AMI does not
replace them.

A destroy leaves the router devices in the tailnet.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | 6.75.0 |
| <a name="requirement_tailscale"></a> [tailscale](#requirement\_tailscale) | 0.30.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_tailscale"></a> [tailscale](#provider\_tailscale) | 0.30.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [aws_iam_instance_profile.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/resources/iam_role_policy) | resource |
| [aws_instance.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/resources/instance) | resource |
| [aws_security_group.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/resources/security_group) | resource |
| [tailscale_federated_identity.this](https://registry.terraform.io/providers/tailscale/tailscale/0.30.0/docs/resources/federated_identity) | resource |
| [aws_iam_outbound_web_identity_federation.this](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/data-sources/iam_outbound_web_identity_federation) | data source |
| [aws_ssm_parameter.ami](https://registry.terraform.io/providers/hashicorp/aws/6.75.0/docs/data-sources/ssm_parameter) | data source |
| [tailscale_device.this](https://registry.terraform.io/providers/tailscale/tailscale/0.30.0/docs/data-sources/device) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_advertise_routes"></a> [advertise\_routes](#input\_advertise\_routes) | CIDRs that the routers advertise to the tailnet. | `list(string)` | n/a | yes |
| <a name="input_client_id"></a> [client\_id](#input\_client\_id) | ID of a Tailscale OAuth client with write access to Devices Core, Auth Keys, and Federated Identities. | `string` | n/a | yes |
| <a name="input_client_secret"></a> [client\_secret](#input\_client\_secret) | Secret of the OAuth client. | `string` | n/a | yes |
| <a name="input_context_id"></a> [context\_id](#input\_context\_id) | Windsor context ID, used in resource names. | `string` | `""` | no |
| <a name="input_hostname_prefix"></a> [hostname\_prefix](#input\_hostname\_prefix) | Prefix of the router device names in the tailnet. | `string` | n/a | yes |
| <a name="input_instance_type"></a> [instance\_type](#input\_instance\_type) | arm64 EC2 instance type of each router. | `string` | `"t4g.micro"` | no |
| <a name="input_operation"></a> [operation](#input\_operation) | Windsor-supplied operation context: "apply" or "destroy". A destroy does not wait for the routers. | `string` | `"apply"` | no |
| <a name="input_region"></a> [region](#input\_region) | AWS region of the VPC. | `string` | `null` | no |
| <a name="input_subnet_ids"></a> [subnet\_ids](#input\_subnet\_ids) | Private subnet IDs, one router in each. Subnets MUST have outbound internet access. | `list(string)` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tailscale tags of the routers. The OAuth client MUST own them. | `list(string)` | <pre>[<br/>  "tag:router"<br/>]</pre> | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | ID of the VPC. Pipe network/aws-vpc's vpc\_id output. | `string` | n/a | yes |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_device_names"></a> [device\_names](#output\_device\_names) | Full tailnet names of the routers. Empty on destroy. |
| <a name="output_federated_identity_id"></a> [federated\_identity\_id](#output\_federated\_identity\_id) | Client ID of the federated identity that the routers join with. |
| <a name="output_instance_ids"></a> [instance\_ids](#output\_instance\_ids) | IDs of the router instances. |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | ID of the router security group. |
<!-- END_TF_DOCS -->
