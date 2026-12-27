---
title: VPN
description: Tailnet settings for the remote access VPN.
stack_name: VPN
stack_backing: Tailscale
---

# VPN

The VPN category has one driver, `tailscale`. The `tailscale` module manages
the policy file, MagicDNS, and split DNS nameservers of the tailnet, and runs
only when `vpn.tailscale.tailnet.manage` is `true`, with or without a cluster.
When `vpn.driver` is `tailscale`, the subnet router runs on EC2 instances on
aws, from the `aws-tailscale-router` module, and in the cluster elsewhere, from
[kustomize/vpn](../../kustomize/vpn/).

<!-- BEGIN_TERRAFORM_MODULES -->

## Modules

- [aws-tailscale-router](aws-tailscale-router/) — Tailscale subnet routers in the private subnets of an AWS VPC.
- [tailscale](tailscale/) — Policy file, MagicDNS, and split DNS nameservers of a Tailscale tailnet.
<!-- END_TERRAFORM_MODULES -->
