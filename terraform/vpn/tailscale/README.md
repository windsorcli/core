---
title: tailscale
description: Policy file, MagicDNS, and split DNS nameservers of a Tailscale tailnet.
---

The module manages settings that apply to every device on one tailnet, the one
that owns the OAuth client. The `vpn` facet adds it when
`vpn.tailscale.tailnet.manage` is `true`, which is off by default. One tailnet
MUST have only one managing context. The setting does not depend on
`vpn.driver` or `platform`, so the managing context needs no cluster.

| Setting | Resource | Value |
| --- | --- | --- |
| Policy file | `tailscale_acl` | `tailnet-policy.hujson` in the context folder |
| MagicDNS | `tailscale_dns_preferences` | `vpn.tailscale.tailnet.magic_dns` |
| Split DNS | `tailscale_dns_split_nameservers` | `vpn.tailscale.tailnet.split_nameservers` |

The blueprint ships no policy file. Write
`contexts/<context>/tailnet-policy.hujson` before you turn management on. It
MUST keep the tags and route approvals that the
[subnet router](../../../kustomize/vpn/) depends on, or on aws those in
[Private cluster API](../../../docs/guides/private-api.md).

## Values

```yaml
vpn:
  driver: tailscale # omit in a context that runs no subnet router
  tailscale:
    tailnet:
      manage: true
      client_id: <secret expression>
      client_secret: <secret expression>
      split_nameservers:
        home.example.com:
          - 10.5.1.10
```

Create a second OAuth client for the module, with read and write access to the
Policy File and DNS scopes. It needs no other scope and no tag.

## A context for the tailnet

When several contexts share a tailnet, give the tailnet its own context, so that
one policy file and one Terraform state cover all of them:

```bash
windsor init tailnet
windsor set context tailnet
```

Add the values above, without `vpn.driver`, to `contexts/tailnet/values.yaml`
and the policy to `contexts/tailnet/tailnet-policy.hujson`, then plan and apply
the component:

```bash
windsor plan terraform vpn/tailscale
```

```bash
windsor apply terraform vpn/tailscale
```

The context also renders core's default Flux kustomizations for the gateway and
private CA, which need a cluster. A bare `windsor apply` tries to install them,
so name the component.

## Adopt an existing tailnet

The module never imports on its own. Without an import, the provider refuses to
replace a policy file that differs from the Tailscale default, and an apply
overwrites the DNS settings it manages. Import the live settings before the
first apply:

```bash
windsor plan terraform vpn/tailscale
cd .windsor/contexts/<context>/terraform/vpn/tailscale
windsor exec -- terraform import module.main.tailscale_acl.this acl
windsor exec -- terraform import module.main.tailscale_dns_preferences.this dns_preferences
windsor exec -- terraform import 'module.main.tailscale_dns_split_nameservers.this["home.example.com"]' home.example.com
```

Skip the split DNS import for a domain that has no nameserver on the tailnet
yet, because the import fails. Plan again. A change in that plan is a difference
between the context and the tailnet, and an apply overwrites the live setting.

## Changes

Edit the policy file or `values.yaml`, then plan and apply. The plan sends a
changed policy to Tailscale for validation, which also runs the `tests` section
of the policy. An apply replaces the whole policy file, including edits made in
the admin console since the last apply. The provider ignores whitespace when it
compares policy files, but not comments.

Destroying the policy resource removes it from state and leaves the live policy
in place. Destroying a DNS resource changes the tailnet, so the facet sets
`destroy: false`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.12.2 |
| <a name="requirement_tailscale"></a> [tailscale](#requirement\_tailscale) | 0.30.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_tailscale"></a> [tailscale](#provider\_tailscale) | 0.30.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [tailscale_acl.this](https://registry.terraform.io/providers/tailscale/tailscale/0.30.0/docs/resources/acl) | resource |
| [tailscale_dns_preferences.this](https://registry.terraform.io/providers/tailscale/tailscale/0.30.0/docs/resources/dns_preferences) | resource |
| [tailscale_dns_split_nameservers.this](https://registry.terraform.io/providers/tailscale/tailscale/0.30.0/docs/resources/dns_split_nameservers) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_client_id"></a> [client\_id](#input\_client\_id) | ID of a Tailscale OAuth client with write access to the policy file and DNS | `string` | n/a | yes |
| <a name="input_client_secret"></a> [client\_secret](#input\_client\_secret) | Secret of the OAuth client | `string` | n/a | yes |
| <a name="input_context_path"></a> [context\_path](#input\_context\_path) | The path to the context folder, which holds tailnet-policy.hujson | `string` | n/a | yes |
| <a name="input_magic_dns"></a> [magic\_dns](#input\_magic\_dns) | Whether MagicDNS is on | `bool` | `true` | no |
| <a name="input_split_nameservers"></a> [split\_nameservers](#input\_split\_nameservers) | Nameserver addresses by domain. Devices send queries for the domain and its subdomains to them. | `map(list(string))` | `{}` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->
