---
title: VPN
description: Tailnet settings for the remote access VPN.
stack_name: VPN
stack_backing: Tailscale
---

# VPN

The VPN category has one driver, `tailscale`. It manages the policy file,
MagicDNS, and split DNS nameservers of the tailnet. The stack only runs when
`vpn.tailscale.tailnet.manage` is `true`, with or without a cluster. The subnet
router is separate: it runs in the cluster from
[kustomize/vpn](../../kustomize/vpn/) when `vpn.driver` is `tailscale`.

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [tailscale](tailscale/) — Policy file, MagicDNS, and split DNS nameservers of a Tailscale tailnet.
<!-- END_TERRAFORM_MODULES -->
