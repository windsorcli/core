---
title: Private cluster API
description: Remove the public endpoint of an EKS API and reach it over a Tailscale subnet router.
---

# Private cluster API

A cloud cluster publishes its Kubernetes API on a public endpoint by default.
`cluster.api_access: private` removes that endpoint. On EKS the API then answers
only inside the VPC, so your laptop and your CI runner need a route into it. The
blueprint provides one when `vpn.driver` is `tailscale`: a *subnet router*, an
EC2 instance that joins your tailnet and forwards traffic into the VPC. A
*tailnet* is your private Tailscale network.

The following `values.yaml` creates an EKS cluster with a private API and a
subnet router.

```yaml
platform: aws

cluster:
  api_access: private

vpn:
  driver: tailscale
  tailscale:
    client_id: <client ID>
    client_secret: <secret expression>
```

```mermaid
flowchart LR
  subgraph tailnet[Tailnet]
    laptop[Laptop]
    runner[CI runner, tag:ci]
  end
  subgraph vpc[VPC]
    router[EC2 subnet router, tag:router]
    api[EKS API endpoint]
  end
  laptop --> router
  runner --> router
  router -->|443| api
```

`cluster.api_access` and `vpn.driver` are independent. If your network already
routes into the VPC, leave `vpn.driver` unset and admit your clients to the
cluster security group yourself.

## Prepare the AWS account

The router holds no Tailscale secret. It proves its identity with a token that
AWS signs for its IAM role, which Tailscale calls *workload identity
federation*. AWS issues those tokens only after outbound web identity federation
is enabled, once per account:

```bash
aws iam enable-outbound-web-identity-federation
```

## Prepare the tailnet

The tailnet policy file decides which devices may advertise routes and who may
use them. The blueprint does not ship or edit your rules. Add the following
entries to the policy, with your `network.cidr_block` in place of
`10.5.0.0/16`.

```json
{
  "tagOwners": {
    "tag:router": [],
    "tag:ci": []
  },
  "autoApprovers": {
    "routes": {
      "10.5.0.0/16": ["tag:router"]
    }
  },
  "grants": [
    {
      "src": ["autogroup:admin", "tag:ci"],
      "dst": ["10.5.0.0/16"],
      "ip": ["tcp:443", "tcp:53", "udp:53"]
    }
  ]
}
```

`autoApprovers` approves the advertised route when the router joins. The `grants`
entry opens the API on port 443 and, for private DNS names, port 53. A route in
`vpn.routes` needs its own `autoApprovers` and `grants` entries.

If the context manages the tailnet (`vpn.tailscale.tailnet.manage: true`), put
the entries in `contexts/<context>/tailnet-policy.hujson`. Otherwise edit the
policy in the Tailscale admin console.

Create an OAuth client with write access to Devices Core, Auth Keys, and
Federated Identities, and select the tag `tag:router`. Set its ID and secret as
`vpn.tailscale.client_id` and `client_secret`.

> [!IMPORTANT]
> Give each context that shares a tailnet its own `network.cidr_block`.
> Tailscale treats routers that advertise the same CIDR as replicas of one
> route.

## Connect your laptop

Join the tailnet as usual. Linux clients ignore subnet routes until you accept
them:

```bash
sudo tailscale set --accept-routes
```

The API's DNS name resolves to addresses inside the VPC, so `kubectl` needs no
DNS change. Names in `dns.private_domain` do need one. Add a split DNS
nameserver for that domain at the VPC resolver, which is the second address
after the start of the VPC CIDR (`10.5.0.2` for `10.5.0.0/16`).

## Run from CI

A GitHub-hosted runner is outside the VPC, so the job joins the tailnet before
it runs Windsor. In the Tailscale admin console, create a federated identity
that trusts your repository's GitHub OIDC token, with write access to Auth Keys
and the tag `tag:ci`. Store its client ID and audience as the repository
variables `TS_CLIENT_ID` and `TS_AUDIENCE`.

The following workflow steps join the tailnet and then run Windsor.

```yaml
permissions:
  id-token: write
  contents: read

steps:
  - uses: tailscale/github-action@v4
    with:
      oauth-client-id: ${{ vars.TS_CLIENT_ID }}
      audience: ${{ vars.TS_AUDIENCE }}
      tags: tag:ci
  - run: sudo tailscale set --accept-routes
  - run: windsor bootstrap
```

The `id-token: write` permission lets the action request the GitHub token. The
job also needs AWS credentials and the router's `client_secret`, the same as any
other `windsor bootstrap` run. On a new cluster, Windsor applies the router
before the cluster, and the runner picks up the route while the job runs.

## Destroy

A destroy removes the router after the cluster, so the job keeps its route until
the cluster is gone. The router's device stays in the tailnet. Remove it in the
Tailscale admin console.

## Under the hood

With `cluster.api_access: private`, the EKS cluster has only its private
endpoint, and `cluster.api_allowed_cidrs` does not apply. The router runs in the
first private subnet, with a second router in another zone when `topology` is
`ha`. It has no public IP address and its security group admits nothing inbound.
The cluster security group admits port 443 from the router's security group.

## Reference

- [terraform/vpn/aws-tailscale-router](../../terraform/vpn/aws-tailscale-router)
- [terraform/cluster/aws-eks](../../terraform/cluster/aws-eks)
- [terraform/vpn/tailscale](../../terraform/vpn/tailscale)
