---
title: VPN
description: Remote access VPN that lets devices outside the site reach private services by their private domain names.
---

A subnet router in the cluster joins the VPN and advertises the address
of the internal gateway. A remote device on the same VPN then reaches every
service under `dns.private_domain`, including when the site is behind CGNAT or
has a dynamic IP address. The site opens no inbound port.

`vpn.driver` selects the driver. The only driver is `tailscale`.

## Architecture

```mermaid
flowchart LR
  device[Remote device]
  tailnet[Tailscale control plane]

  subgraph ns[system-vpn]
    operator[Deployment operator]
    connector[Connector subnet-router]
    router[StatefulSet<br/>subnet router]
    oauth[(Secret operator-oauth)]
  end

  subgraph gw[system-gateway]
    gateway[internal Gateway<br/>:443]
  end

  subgraph dns[system-dns]
    resolver[private DNS<br/>:53]
  end

  operator -->|reads| oauth
  operator -.watches.-> connector
  operator ==>|creates| router
  operator -->|creates auth keys| tailnet
  device <-->|encrypted traffic| router
  router -->|gateway.internal.ip| gateway
  router -->|gateway.internal.ip| resolver
```

The Tailscale operator reads the `Connector` resource, creates an auth key with
the OAuth client, and runs the subnet router as a StatefulSet with two
replicas, spread across nodes where the cluster has more than one. Each replica
joins the tailnet as its own device, and Tailscale fails over between them. The
router advertises `gateway.internal.ip` as a `/32`, plus each CIDR in
`vpn.routes`. The cluster's private DNS server answers on
`gateway.internal.ip`, so one route carries both the DNS queries and the
traffic to the services.

## Recipes

### Connect a tailnet

Add the tags and the route approval to the tailnet policy file. Replace
`10.5.1.10` with the value of `gateway.internal.ip`:

```json
{
  "tagOwners": {
    "tag:k8s-operator": [],
    "tag:k8s": ["tag:k8s-operator"]
  },
  "autoApprovers": {
    "routes": {
      "10.5.1.10/32": ["tag:k8s"]
    }
  }
}
```

Create an OAuth client in the Tailscale admin console with write access to
Devices Core and Auth Keys, and select the tag `tag:k8s-operator` for each.
Store its secret in a secret manager. Set `client_secret` to the expression
`secret("MyVault", "tailscale-operator", "clientSecret")` inside `${...}`, with
the names of your vault, item, and field:

```yaml
dns:
  private_domain: home.example.com

gateway:
  internal:
    ip: 10.5.1.10

vpn:
  driver: tailscale
  tailscale:
    client_id: kAbCdEfCNTRL
    client_secret: <secret expression>
```

To keep the policy file and DNS settings in the context instead of the admin
console, turn on `vpn.tailscale.tailnet.manage` in one context per tailnet. That
context can be this one or a context with no cluster. See
[terraform/vpn/tailscale](../../terraform/vpn/tailscale/).

When the blueprint finishes, Windsor prints the remaining tailnet steps with
this context's addresses and device names, and links to each admin console page.

### Resolve private names on remote devices

On the DNS page of the admin console, add a custom nameserver with the address
in `gateway.internal.ip`. Turn on split DNS for it and enter the value of
`dns.private_domain`. Devices then send only the queries for that domain
through the VPN.

Linux devices ignore advertised routes until `tailscale set --accept-routes`
runs on them.

### Use a DNS server outside the cluster

With `dns.private.driver` set to `pdns-remote` or `none`, the DNS server is
outside the cluster. Enter its address as the split DNS nameserver. If remote
devices have no other route to it, add the address to `vpn.routes`:

```yaml
vpn:
  routes:
    - 10.5.0.2/32
```

Each route in `vpn.routes` needs its own approval in `autoApprovers`.

## Operations

- `kubectl get connector subnet-router` shows the advertised routes and the `ConnectorReady` status. The status reports that the operator created the router's resources. The Machines page of the admin console shows whether the device is connected.
- If the operator pod restarts with `creating operator authkey` in its log, Tailscale refused the OAuth client. `401 Unauthorized` with `API token invalid` means that the client ID or secret is wrong. For any other error, check the client's scopes and its tag `tag:k8s-operator`.
- If the device is connected but services time out, its route awaits approval. Approve it on the Machines page, under the route settings of `<context>-router-0` and `<context>-router-1`. `autoApprovers` applies only when a device first advertises a route.
- The operator reads the OAuth client at startup. After a rotation, restart the `operator` Deployment.
- `windsor destroy` removes the `<context>-router-0` and `<context>-router-1` devices while the operator still runs. The `<context>-operator` device stays in the tailnet. Remove it on the Machines page, along with the OAuth client, the split DNS entry, and the policy file entries.

## Security

- The `system-vpn` namespace enforces the `privileged` Pod Security level. The operator adds a privileged init container to the subnet router, which turns on IP forwarding.
- The operator and the router's main container run as a non-root user with no capabilities. The router uses userspace networking, so it needs no TUN device.
- The router advertises no node, pod, or service network. The tailnet policy decides which devices and ports can use the advertised routes.
- The operator's API server proxy and its IngressClass are off. Tailscale Funnel is not used.
- Windsor writes the OAuth client to the Secret `operator-oauth` in `system-vpn`.

## Substitutions

| Name | Required when | Description |
|---|---|---|
| `vpn_device_prefix` | always | Context name in lowercase, with `_` as `-`. The devices are named `<prefix>-operator`, `<prefix>-router-0`, and `<prefix>-router-1`. |
| `vpn_routes` | always | JSON list of the advertised CIDRs. |

## Components

### `tailscale`

_Enabled when `vpn.driver == 'tailscale'`._

The install tier holds the Tailscale operator HelmRelease. The resources tier holds the `subnet-router` Connector and the ProxyClass that sets its container settings.

### `tailscale/chart-registry`

_Enabled when `charts.registry` is set, or is unset and the `*` entry in `registries` has an `endpoint`._

Pulls the operator chart from the chart registry.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `gateway` | always | The internal gateway holds the advertised address. |

## See also

- [contexts/_template/facets/addon-vpn.yaml](../../contexts/_template/facets/addon-vpn.yaml) for the facet wiring.
- Related add-ons: [dns](../dns/), [gateway](../gateway/).
