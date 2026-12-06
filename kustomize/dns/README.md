---
title: DNS
description: external-dns for hostname publication and (opt-in) coredns or PowerDNS for in-cluster private DNS.
stack_name: DNS
---

Two halves, both gated independently.

`external-dns` publishes Kubernetes Service / Gateway / HTTPRoute
hostnames to a real DNS zone (Route53, Azure DNS, or in-cluster
coredns). It's active whenever `dns.public_domain` or
`dns.private_domain` is set.

`coredns` is an in-cluster authoritative private DNS server with an
etcd backend. It's active when `dns.private.driver` is `coredns`,
and lets workstations resolve `*.<dns.private_domain>` without
needing a cloud zone.

`pdns` is a second in-cluster authoritative private DNS server. It is
active when `dns.private.driver` is `pdns`. PowerDNS keeps its zones in
a CloudNativePG database, and external-dns writes records through the
PowerDNS REST API. `pdns` replaces `coredns` as a whole; a context
runs one of them.

PowerDNS answers on the internal gateway address only. It is not exposed
to the internet, and `dns.public_domain` is served there as a hostname zone
for private resolution.

`pdns-remote` points external-dns at an existing PowerDNS server instead.
It installs no server, database or zone-init Job, and it requires
`dns.private.pdns.url` and `dns.private.pdns.api_key`.

Both halves run from a single Kustomization path (`dns`). They're
wired through the same facet entry with different component
selections.

## Recipes

`external-dns` runs everywhere DNS publication is needed and watches
Gateway / HTTPRoute resources. The install tier creates the `system-dns`
namespace, labelled `use-custom-ca: "true"` so it receives the cluster trust
bundle. The resources tier holds the one ServiceAccount every instance
shares (the `account` variant) and runs one instance per zone as a named
variant (`public`, `private`), each with its own HelmRepository. The
provider component selects where each instance writes records. coredns and
etcd only run when private DNS is opted in.

### Public DNS on AWS (Route53)

```mermaid
flowchart LR
  client((Client))

  subgraph systemdns[system-dns]
    edns[external-dns controller<br/>route53 provider]
  end

  gateways[Gateway / HTTPRoute<br/>hostnames]
  zone[(Route53 hosted zone)]
  gw[(Cluster gateway)]

  edns -. watches .-> gateways
  edns -. publishes A / CNAME .-> zone
  client -. resolves hostname .-> zone -. returns gateway IP .-> client
  client ==> gw
```

```yaml
- name: dns
  dependsOn: [policy-resources, gateway-install]
  install: {}
  resources:
    - name: account
      components: [service-account]
    - name: public
      dependsOn: [dns-resources-account]
      components:
        - external-dns
        - external-dns/providers/route53
        - external-dns/sources/gateway-httproute
      substitutions:
        external_dns_name: external-dns-public
        external_dns_domain: example.com
        external_dns_zone_type: public
        external_dns_zone_id_filter: <terraform_output('dns-zone', 'zone_id')>
        aws_region: us-east-1
        txt_owner_id: my-cluster
```

### Public DNS on Azure

```mermaid
flowchart LR
  client((Client))

  subgraph systemdns[system-dns]
    edns[external-dns controller<br/>azure provider]
  end

  gateways[Gateway / HTTPRoute<br/>hostnames]
  zone[(Azure DNS zone)]
  gw[(Cluster gateway)]

  edns -. watches .-> gateways
  edns -. publishes A / CNAME .-> zone
  client -. resolves hostname .-> zone -. returns gateway IP .-> client
  client ==> gw
```

```yaml
- name: dns
  dependsOn: [policy-resources, gateway-install]
  install: {}
  resources:
    - name: account
      components:
        - service-account
        - service-account/providers/azure
      substitutions:
        external_dns_client_id: <terraform_output('cluster', 'external_dns_client_id')>
        external_dns_tenant_id: <terraform_output('cluster', 'tenant_id')>
    - name: public
      dependsOn: [dns-resources-account]
      components:
        - external-dns
        - external-dns/providers/azure
        - external-dns/sources/gateway-httproute
      substitutions:
        external_dns_name: external-dns-public
        external_dns_domain: example.com
        external_dns_azure_provider: azure
        external_dns_subscription_id: <terraform_output('dns-zone', 'subscription_id')>
        external_dns_resource_group: <terraform_output('dns-zone', 'resource_group_name')>
        external_dns_tenant_id: <terraform_output('cluster', 'tenant_id')>
        txt_owner_id: my-cluster
```

### Private DNS (coredns) on a local or metal cluster

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph systemdns[system-dns]
    edns[external-dns<br/>coredns provider]
    coredns[coredns]
    etcd[etcd StatefulSet]
    lb[Service type=LoadBalancer]
  end

  pki[(private ClusterIssuer)]
  resolver[(workstation / LAN resolver)]

  flux ==> edns
  flux ==> coredns
  edns -.writes records.-> etcd
  coredns -.reads.-> etcd
  pki -.issues etcd peer/server TLS.-> etcd
  coredns --> lb
  resolver -.queries.-> lb
```

```yaml
- name: dns
  dependsOn: [pki-install]
  install:
    components:
      - coredns
      - coredns/etcd
      - coredns/loadbalancer
      - coredns/cilium
    substitutions:
      private_domain: example.local
      dns_loadbalancer_ip: 10.5.1.10
  resources:
    - name: account
      components: [service-account]
    - name: private
      dependsOn: [dns-resources-account]
      components:
        - external-dns
        - external-dns/providers/coredns
      substitutions:
        external_dns_name: external-dns-private
        external_dns_domain: example.local
```

external-dns writes into the in-cluster coredns etcd backend, whose
peer and server certs come from the pki `private` ClusterIssuer. With
the Cilium driver (the Talos default on both local and metal clusters)
a LoadBalancer Service publishes coredns at the configured IP via
Cilium L2/ARP. Under the Envoy driver coredns is reached through the
gateway's port-53 listener (`coredns/gateway`) instead.

The wiring is identical on a local workstation and on metal; they
differ in who queries that IP. On a local cluster it sits on the
workstation's bridge network and the workstation points its stub
resolver at it. On metal it is a routable LAN address, so LAN clients
or an upstream resolver that forwards `*.<dns.private_domain>` query it.
In both cases coredns shares the internal gateway's address,
`gateway.internal.ip`, which those resolvers MUST be able to reach.

### Private DNS (pdns) on a local or metal cluster

```mermaid
flowchart LR
  flux[Flux kustomize-controller]

  subgraph systemdns[system-dns]
    edns[external-dns<br/>pdns provider]
    pdns[PowerDNS<br/>gpgsql backend]
    db[(pdns-db<br/>CloudNativePG)]
    init[zone-init Job]
    lb[Service type=LoadBalancer]
  end

  resolver[(workstation / LAN resolver)]

  flux ==> edns
  flux ==> pdns
  init -.creates zones through API.-> pdns
  edns -.writes records through API.-> pdns
  pdns -.reads and writes.-> db
  pdns --> lb
  resolver -.queries.-> lb
```

```yaml
- name: dns
  dependsOn: [database-install, cni-install]
  install:
    components:
      - pdns
      - pdns/loadbalancer
      - pdns/cilium
    substitutions:
      private_domain: example.local
      public_domain: ""
      dns_loadbalancer_ip: 10.5.1.10
  resources:
    - name: account
      components: [service-account]
    - name: private
      dependsOn: [dns-resources-account]
      components:
        - external-dns
        - external-dns/providers/pdns
      substitutions:
        external_dns_name: external-dns-private
        external_dns_domain: example.local
        txt_owner_id: my-cluster
```

The install tier waits for the CloudNativePG operator, then applies the
`pdns-db` Cluster, PowerDNS, and the zone-init Job. A health check on the
Cluster's Ready condition holds the tier until the database accepts
connections. The zone-init Job creates each zone through the API, because
external-dns does not create zones. It creates the private zone, the public
zone where PowerDNS serves it, and each zone in `dns.private.pdns.zones`, and
skips zones that already exist. The API listens on the `pdns-api` ClusterIP
Service unless `dns.private.pdns.api.expose` is `true`. The API key comes from the `pdns-api` Secret that
the facet writes from `dns.private.pdns.api_key`, or from a generated key when that is unset. Port 53 is exposed the same
way as `coredns`: a LoadBalancer Service under Cilium, or a route on the
Envoy gateway.

### Recursor

PowerDNS is authoritative only, so a router that forwards a whole apex such as
`example.com` to it loses every name outside the private zones. Setting
`dns.private.recursor.enabled` to `true` runs a PowerDNS Recursor on port 53 of
the internal gateway address, and the authoritative server moves to the
`pdns` ClusterIP Service. The recursor forwards `dns.private_domain` and each
zone in `dns.private.pdns.zones` to that Service. It resolves every other name
live, so MX, TXT, and `_acme-challenge` records come from the public DNS.

`dns.private.recursor.upstreams` lists resolvers to forward those other names
to; unset, the recursor resolves from the root servers. The recursor answers
only the CIDRs in `dns.private.recursor.allow_from`, which defaults to
`network.cidr_block` and the RFC 1918 ranges. Only the `pdns` driver supports
the recursor.

```yaml
dns:
  private:
    driver: pdns
    recursor:
      enabled: true
```

### Serving other clusters

Another cluster can write records into this server with the `pdns-remote`
driver. On the serving cluster, list the zones the other cluster writes to
in `dns.private.pdns.zones`, and set `dns.private.pdns.api.expose` to serve
the API over TLS on port 8443 of the internal gateway address. A sidecar in
the PowerDNS pod terminates TLS with a certificate from the cluster CA, valid
for `pdns-api.<dns.private_domain>` and `gateway.internal.ip`. Under the
Cilium gateway, a LoadBalancer Service shares that address. Under the Envoy
gateway, a TCP listener on the internal Gateway passes the TLS connection
through to the sidecar, which requires
`gateway.internal.service_type: LoadBalancer`. Both paths admit only sources
in `dns.private.pdns.api.allowed_cidrs`, which defaults to
`network.cidr_block`.

The writing cluster trusts the serving cluster's CA by listing it in
`pki.trusted_cas`. Its external-dns pods carry the `use-custom-ca: "true"`
label, so the injection policy mounts the cluster trust bundle into them. The
injection policy requires `policies.enabled`. Read the CA from the serving
cluster:

```bash
windsor exec -- kubectl -n system-dns get secret pdns-api-tls -o jsonpath='{.data.ca\.crt}' | base64 -d
```

```yaml
# Serving cluster
dns:
  private_domain: manager.example.com
  private:
    driver: pdns
    pdns:
      zones:
        - home.example.com
      api:
        expose: true
```

```yaml
# Writing cluster
dns:
  private_domain: home.example.com
  private:
    driver: pdns-remote
    pdns:
      url: https://192.168.3.41:8443
pki:
  trusted_cas:
    - |
      -----BEGIN CERTIFICATE-----
      ...
      -----END CERTIFICATE-----
```

Exposing the API requires `dns.private.pdns.api_key` on the serving cluster.
The writing cluster's `dns.private.pdns.api_key` MUST equal it.

## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `public_domain` | `coredns/public-zone` or `pdns` is enabled | Public domain the in-cluster DNS server also serves. `dns.public_domain` where the server serves the public zone, otherwise empty. |
| `private_domain` | `coredns` or `pdns` is enabled | Private domain the in-cluster DNS server serves. Always `dns.private_domain`. |
| `external_dns_name` | a `resources/external-dns` instance is enabled | HelmRelease name of the instance: `external-dns-public` for the public zone, `external-dns-private` for the private zone. |
| `external_dns_domain` | a `resources/external-dns` instance is enabled | Domain filter for the instance: `dns.public_domain` or `dns.private_domain`. |
| `external_dns_zone_type` | `resources/external-dns/providers/route53` is enabled | Route53 zone type of the instance, `public` or `private`. Combined with `external_dns_zone_id_filter` to lock the controller onto one zone. |
| `external_dns_zone_id_filter` | `resources/external-dns/providers/route53` or `cloudflare` is enabled | Zone ID to constrain the instance to. Public: `terraform_output('dns-zone', 'zone_id')`. Private: `terraform_output('network', 'private_zone_id')`. |
| `external_dns_azure_provider` | `resources/external-dns/providers/azure` is enabled | Azure provider of the instance: `azure` for the public zone, `azure-private-dns` for the VNet-linked private zone. |
| `external_dns_subscription_id` | `resources/external-dns/providers/azure` is enabled | Azure subscription holding the instance's DNS zone. Public: `terraform_output('dns-zone', 'subscription_id')`. Private: `terraform_output('network', 'subscription_id')`. |
| `external_dns_resource_group` | `resources/external-dns/providers/azure` is enabled | Azure resource group holding the instance's DNS zone. Public: `terraform_output('dns-zone', 'resource_group_name')`. Private: `terraform_output('network', 'resource_group_name')`. |
| `external_dns_tenant_id` | `service-account/providers/azure` or `resources/external-dns/providers/azure` is enabled | Azure AD tenant for the external-dns workload identity. Sourced from `terraform_output('cluster', 'tenant_id')`. |
| `external_dns_client_id` | `service-account/providers/azure` is enabled | Client ID of the external-dns managed identity, set on the shared ServiceAccount. Sourced from `terraform_output('cluster', 'external_dns_client_id')`. |
| `aws_region` | `resources/external-dns/providers/route53` is enabled | AWS region for external-dns's Route53 API calls. Sourced from top-level `aws.region`. |
| `google_project_id` | `resources/external-dns/providers/google` is enabled | GCP project external-dns's Cloud DNS API calls run against. Sourced from `gcp.project_id`. |
| `external_dns_service_account_email` | `service-account/providers/google` is enabled | Email of the external-dns Google Service Account, set on the shared ServiceAccount. Sourced from `terraform_output('cluster', 'external_dns_service_account_email')`. |
| `txt_owner_id` | a `resources/external-dns` instance uses a registry-backed provider | Unique TXT-record owner ID for external-dns's registry. Keeps multiple external-dns instances in the same zone from clobbering each other's records. Threaded via Flux postBuild from the `values-dns` ConfigMap the CLI generates. |
| `pdns_zones` | `pdns` is enabled | Space-separated extra zones the zone-init Job creates. `dns.private.pdns.zones`, or empty. |
| `pdns_api_ip_addresses` | `pdns/api` is enabled | JSON list of IP SANs on the API certificate. `[gateway.internal.ip]`, or `[]` when unset. |
| `pdns_api_allowed_cidrs` | `pdns/api/cilium` or `pdns/api/gateway` is enabled | JSON list of source CIDRs that reach the exposed API. `dns.private.pdns.api.allowed_cidrs`, defaulting to `[network.cidr_block]`. |
| `dns_loadbalancer_ip` | `coredns/cilium`, `pdns/cilium` or `pdns/api/cilium` is enabled | External IP for the coredns or PowerDNS Service, shared with the internal gateway. Sourced from `gateway.internal.ip`. |

## Components

### `external-dns`

_Enabled when `dns.public_domain` or `dns.private_domain` is set._

The `external-dns` HelmRepository in `system-dns`, shared by every instance.

### `service-account`

_Enabled when the `account` variant, present whenever an external-dns instance is._

The shared `external-dns` ServiceAccount in `system-dns`. Every instance runs under it, so the cloud identity bindings (AWS Pod Identity, the Azure federated credential, the GKE Workload Identity binding) cover the public and the private instance alike. It lives in the resources tier so that on an in-place upgrade it applies after the install tier has removed the old HelmRelease, whose uninstall deletes a ServiceAccount of the same name.

### `service-account/providers/azure`

_Enabled when platform is Azure._

Adds the workload identity label and the client and tenant ID annotations to the shared ServiceAccount.

### `service-account/providers/google`

_Enabled when platform is GCP._

Adds the `iam.gke.io/gcp-service-account` annotation to the shared ServiceAccount.

### `resources/external-dns`

_Enabled when one named variant per zone: `public` when `dns.public_domain` is set, `private` when `dns.private_domain` is set._

The `external-dns` HelmRelease for one zone, named by `${external_dns_name}` and filtered to `${external_dns_domain}`. Watches Service / Ingress / Gateway / HTTPRoute resources and publishes their hostnames as DNS records. Runs under the shared ServiceAccount, with provider auth handled by the provider component.

### `resources/external-dns/providers/route53`

_Enabled when platform is AWS._

Patches the HelmRelease for the Route53 provider: `provider.aws.usePodIdentity: true`, `region: ${aws_region}`, `zoneType: ${external_dns_zone_type}`, `--zone-id-filter=${external_dns_zone_id_filter}`.

### `resources/external-dns/providers/azure`

_Enabled when platform is Azure._

Patches the HelmRelease for the Azure provider, `${external_dns_azure_provider}` being `azure` for the public zone and `azure-private-dns` for the private one, with federated workload identity.

### `resources/external-dns/providers/google`

_Enabled when platform is GCP._

Patches the HelmRelease for the Google provider: `provider.name: google` and `--google-project=${google_project_id}`. Cloud DNS serves public and private zones through the same API.

### `resources/external-dns/providers/hetzner`

_Enabled when platform is Hetzner._

Patches the HelmRelease for Hetzner DNS through the external-dns webhook provider, reading the API token from the `hetzner-dns` Secret.

### `resources/external-dns/providers/cloudflare`

_Enabled when `dns.public.driver` is `cloudflare`._

Patches the HelmRelease for the in-tree Cloudflare provider, reading the API token from the `cloudflare-dns` Secret and locking the instance to `--zone-id-filter=${external_dns_zone_id_filter}`.

### `resources/external-dns/providers/cloudflare/proxied`

_Enabled when `dns.public.cloudflare.proxied` is true._

Adds `--cloudflare-proxied`, so the records the instance writes pass through the Cloudflare proxy.

### `resources/external-dns/providers/coredns`

_Enabled when `dns.private.driver: coredns` (provides DNS through the in-cluster coredns)._

Patches the HelmRelease for the CoreDNS provider, writing records into the in-cluster coredns etcd backend instead of a cloud DNS zone.

### `resources/external-dns/providers/pdns`

_Enabled when `dns.private.driver: pdns`._

Patches the HelmRelease for the PowerDNS provider. The instance writes through `http://pdns-api.system-dns.svc.cluster.local:8081` with the API key from the `pdns-api` Secret.

### `resources/external-dns/providers/pdns-remote`

_Enabled when `dns.private.driver: pdns-remote`._

Patches the HelmRelease for the PowerDNS provider against an existing server. The instance writes through `dns.private.pdns.url` and `dns.private.pdns.server_id` with the key from the `pdns-api` Secret. The zones MUST already exist on the server. The driver installs no server, database or zone-init Job. The pods carry the `use-custom-ca: "true"` label, which mounts the cluster trust bundle with the `pki.trusted_cas` roots.

### `resources/external-dns/sources/gateway-httproute`

_Enabled when `gateway.enabled: true`._

Adds `gateway-httproute` to external-dns's `sources` list so the Gateway API's `HTTPRoute` hostnames are published. Requires the Gateway API CRDs to be present.

### `coredns/public-zone`

_Enabled when `dns.private.driver: coredns` AND `dns.public_domain` is set, on platforms without a provider DNS zone._

Adds a `${public_domain}` zone to the in-cluster coredns server block, so a local or metal cluster answers for the public domain as well as the private one.

### `coredns`

_Enabled when `dns.private.driver: coredns`._

Helm release of `coredns` in `system-dns`. In-cluster private DNS server. Serves only `dns.private_domain` and refuses every other name.

| Variant | Enabled when | Effect |
|---|---|---|
| `etcd` | `dns.private.driver: coredns` | etcd StatefulSet for coredns to use as a persistent backend for the `etcd` plugin. mTLS between coredns and etcd peers, certs issued by the `private` ClusterIssuer. |
| `prometheus` | `dns.private.driver: coredns` AND `telemetry.metrics.enabled: true` | Enables the chart's metrics Service and ServiceMonitor so this coredns instance is scraped by kube-prometheus-stack. The unfiltered `prometheus/alerts/coredns` rules then cover it automatically alongside the cluster's built-in CoreDNS. |
| `ha` | `dns.private.driver: coredns` AND `topology == 'ha'` | Patches the coredns HelmRelease for HA (multi-replica + leader election). |
| `loadbalancer` | `dns.private.driver: coredns` AND `gateway.driver == 'cilium'` | Adds a `Service type=LoadBalancer` for coredns at `${dns_loadbalancer_ip}` so the cluster's private DNS is reachable from outside the cluster (workstation pointing at the bench IP). |
| `cilium` | `dns.private.driver: coredns` AND `gateway.driver == 'cilium'` | Cilium-specific patches on coredns (typically LB-sharing annotations matching the Cilium gateway's IP pool). |
| `gateway` | `dns.private.driver: coredns` AND `gateway.enabled: true` | Wires a Gateway API listener / route so coredns is reachable through the cluster Gateway (UDP/TCP 53). |

### `pdns`

_Enabled when `dns.private.driver: pdns`._

PowerDNS Authoritative in `system-dns`: a Deployment, a ConfigMap, the `pdns` Service on port 53 and the `pdns-api` ClusterIP Service on port 8081. The `pdns-db` CloudNativePG Cluster holds the zones. A Job applies the numbered SQL files in `install/pdns/database/migrations/` in order and records each in `schema_migrations`, and PowerDNS waits for the latest version before it starts. The `pdns-zone-init` Job creates the private zone, the public zone where PowerDNS serves it, and the zones in `dns.private.pdns.zones` through the API. The API accepts connections from external-dns and the zone-init Job, and the TLS sidecar accepts the sources of the `api/cilium` or `api/gateway` component when one is enabled, the database accepts PowerDNS, the migration Job, its own instances and the database operator, and port 53 accepts any source. The pods read the API key and the database credentials from Secrets.

| Variant | Enabled when | Effect |
|---|---|---|
| `prometheus` | `dns.private.driver: pdns` AND `telemetry.metrics.enabled: true` | ServiceMonitor on the API metrics endpoint, and a policy that admits Prometheus. |
| `ha` | `dns.private.driver: pdns` AND `topology == 'ha'` | Two PowerDNS replicas and three database instances with required anti-affinity. |
| `loadbalancer` | `dns.private.driver: pdns` AND `gateway.driver == 'cilium'` | Sets the `pdns` Service to type LoadBalancer. |
| `cilium` | `dns.private.driver: pdns` AND `gateway.driver == 'cilium'` | LBIPAM annotations that share the internal gateway's address at `${dns_loadbalancer_ip}`. |
| `gateway` | `dns.private.driver: pdns` AND `gateway.driver == 'envoy'` AND `gateway.enabled: true` | TCPRoute and UDPRoute on port 53 through the internal gateway. |
| `api` | `dns.private.driver: pdns` AND `dns.private.pdns.api.expose: true` | Adds a ghostunnel sidecar that serves the API over TLS on port 8443, the `pdns-api-tls` ClusterIP Service, and the `pdns-api-tls` Certificate from the `private` ClusterIssuer with IP SANs from `${pdns_api_ip_addresses}`. |
| `api/cilium` | `dns.private.driver: pdns` AND `dns.private.pdns.api.expose: true` AND `gateway.driver: cilium` | Sets `pdns-api-tls` to type LoadBalancer on `${dns_loadbalancer_ip}` with `loadBalancerSourceRanges` from `${pdns_api_allowed_cidrs}` and no node ports. Cilium drops load balancer clients outside those CIDRs. A CiliumNetworkPolicy admits port 8443 from the `world` and `remote-node` entities, because Cilium marks traffic that another node forwards as `world` in tunnel mode and as `remote-node` in native routing mode. |
| `api/gateway` | `dns.private.driver: pdns` AND `dns.private.pdns.api.expose: true` AND `gateway.driver: envoy` | Adds a TCPRoute from the `pdns-api` listener on the internal Gateway to `pdns-api-tls`. A SecurityPolicy admits clients in `${pdns_api_allowed_cidrs}` and denies the rest. A NetworkPolicy admits port 8443 from the internal gateway's Envoy pods. |

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `pki-install` | `dns.private.driver: coredns` | coredns's etcd peer / server certs are issued by the `private` ClusterIssuer; cert-manager must be reconciling first. |
| `gateway-install` | `gateway.enabled: true` | external-dns with `sources: [gateway-httproute]` crash-loops on `no matches for kind HTTPRoute` if the Gateway API CRDs aren't installed yet. |
| `policy-resources` | `workstation.runtime == 'docker-desktop'` | docker-desktop runs Kyverno in restricted-PSA mode for system-dns; the baseline policies need to be reconciling before coredns pods are admitted. |
| `cni` | `dns.private.driver: coredns` or `pdns` AND `gateway.driver == 'cilium'` | The `cilium` and `loadbalancer` components rely on Cilium's L2 IP-sharing infrastructure being live. |
| `database-install` | `dns.private.driver: pdns` | The `pdns-db` Cluster needs the CloudNativePG operator and its CRDs. |


## See also

- [contexts/_template/facets/platform-aws.yaml](../../contexts/_template/facets/platform-aws.yaml) for Route53 wiring.
- [contexts/_template/facets/platform-azure.yaml](../../contexts/_template/facets/platform-azure.yaml) for Azure DNS wiring.
- [contexts/_template/facets/addon-private-dns.yaml](../../contexts/_template/facets/addon-private-dns.yaml) for coredns and etcd wiring.
- PowerDNS wiring also lives in the addon-private-dns facet.
- [terraform/dns/zone/route53/](../../terraform/dns/zone/route53/) for the Route53 zone creation (separate from this add-on).
- [terraform/dns/zone/azure-dns/](../../terraform/dns/zone/azure-dns/) for the Azure DNS zone creation.
- Related add-ons: [pki](../pki/) (etcd certs), [database](../database/) (pdns-db), [gateway](../gateway/) (HTTPRoute source), [policy](../policy/).
