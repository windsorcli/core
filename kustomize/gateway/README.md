---
title: Gateway
description: Gateway API implementation (Envoy Gateway or Cilium) and the cluster's external and internal Gateways.
---

The cluster's traffic entrypoints, via the Kubernetes Gateway API. Two
Gateways can exist: `external`, provisioned when `dns.public_domain` is
set, and `internal`, provisioned when `dns.private_domain` is set
(workstation and dev mode default it to `test`). A gateway also exists
without its domain when `gateway.<name>.enabled` is `true`; it then
publishes no DNS records. A LoadBalancer gateway admits `ListenerSet`
resources from namespaces labeled `gateway.windsorcli.dev/<name>: "true"`. A
NodePort gateway admits them too when `gateway.<name>.node_ports` maps each
listener port to a node port. Two driver options.

Envoy Gateway is the default: a dedicated control-plane and data-plane
Envoy stack installed by Helm. It is heavier than Cilium's built-in path
and supports L7 features Cilium does not — `HTTPRouteFilter`, ext_authz,
and response header and body rewrites. The catch-all 404 uses it.

The `cilium` driver uses Cilium's built-in Gateway API implementation. A
single dataplane handles L3/L4 and L7, and LoadBalancer Services share
IPs via Cilium LBIPAM. No separate Helm release: the install tier
installs only the GatewayClass, the Cilium operator (owned by the `cni`
add-on) is the controller, and the resources tier patches the Gateway
with Cilium's LBIPAM annotations so multiple Gateways can share one IP.

The add-on is a `flux:` system entry (`gateway`) so Flux can install
the Gateway API CRDs and the controller workloads before the
`Gateway` CR that targets them. `install` ships the Gateway API CRDs
plus the operator Helm release (envoy) or just the GatewayClass
(cilium); LB-mode patches and Prometheus monitor go here. `resources`
ships one named variant per Gateway (`gateway-resources-external`,
`gateway-resources-internal`), each rendering the `Gateway`, its
certificate, and its `EnvoyProxy` from the same files through the
`${gateway_name}` substitution, plus per-feature patches (catch-all
404, DNS listeners, fixed LB address, Flux webhook). Utility surfaces
(CoreDNS listeners, the Flux webhook) bind to `internal` only. The tier
implicitly depends on `install` (compiled name: `gateway-install`).

Facets that attach an HTTPRoute read its parent from one of two route
targets instead of choosing a Gateway themselves. Each target has a
`name`, `domain` and `ip`:

| Target | Use for | Gateway |
|---|---|---|
| `gateway_endpoints.public` | Services that browsers and remote machines reach | `external` when it exists, else `internal` |
| `gateway_endpoints.private` | Operator-only services | `internal` when it exists, else none |

`private` never falls back to `external`, so operator-only services stay
off the internet. A target with no Gateway has an empty `name`, `domain`
and `ip`. `domain` is the chosen Gateway's domain (`dns.public_domain` for
`external`, `dns.private_domain` for `internal`) and falls back to the
other domain when that one is unset. `ip` is `gateway.external.ip` or
`gateway.internal.ip`. On Hetzner, which has no internal Gateway, `public`
resolves to `external` and `private` is empty.

## Recipes

Each Gateway listens on HTTPS (and HTTP for redirect) with a cert
issued by one of the pki add-on's ClusterIssuers: the public issuer for
`external`, `private` for `internal`. external-dns publishes its
hostname, and for the LoadBalancer modes the LB controller assigns its
IP. The diagrams show one Gateway.

### Envoy + LoadBalancer (cloud default)

```mermaid
flowchart LR
  client((Client))

  subgraph systemgateway[system-gateway]
    op[Envoy Gateway operator]
    gw[Gateway<br/>HTTPS + default-404]
    routes[HTTPRoutes from apps]
    svc[Service type=LoadBalancer]
    envoy[Envoy data-plane]
  end

  cloudlb[(Cloud load balancer)]
  lbctrl[(LB controller)]
  cert[(pki Certificate)]
  dns[(external-dns)]
  app[App workloads]

  client ==> cloudlb ==> svc ==> envoy ==> app
  op -. provisions .-> svc & envoy
  gw -. classOf .-> op
  routes -. attach .-> gw
  cert -. TLS .-> gw
  svc -. requests IP .-> lbctrl -. provisions .-> cloudlb
  dns -. publishes hostname .-> cloudlb
```

Bold path is the request flow; dotted is the control wiring that sets
it up. The operator turns the Gateway + HTTPRoutes into a running Envoy
data-plane behind a LoadBalancer Service; the LB controller provisions
the cloud LB and external-dns publishes its hostname.

```yaml
flux:
  - name: gateway
    install:
      components: [envoy, envoy/prometheus]
    resources:
      - name: internal
        dependsOn: [pki-resources, lb-install]
        components:
          - envoy/proxy
          - envoy/loadbalancer
          - envoy/loadbalancer/kube-vip-ip
          - envoy/parameters
          - envoy/default-404
          - lb-address
          - flux-webhook
        substitutions:
          gateway_name: internal
          gateway_class_name: envoy
          gateway_domain: example.internal
          gateway_cert_issuer: private
          gateway_loadbalancer_ip: 10.5.1.10
          gateway_dns_target: 10.5.1.10
```

The data-plane Service is exposed through the LB controller.

### Envoy + NodePort (local dev / single-host)

```mermaid
flowchart LR
  client((Client / workstation))

  subgraph systemgateway[system-gateway]
    op[Envoy Gateway operator]
    gw[Gateway<br/>HTTPS]
    routes[HTTPRoutes from apps]
    svc[Service type=NodePort]
    envoy[Envoy data-plane]
  end

  node[(Node host ports<br/>+ NodePorts: DNS 53, Flux webhook 9292)]
  cert[(pki Certificate)]
  app[App workloads]

  client ==> node ==> svc ==> envoy ==> app
  op -. provisions .-> svc & envoy
  gw -. classOf .-> op
  routes -. attach .-> gw
  cert -. TLS .-> gw
```

```yaml
flux:
  - name: gateway
    install:
      components: [envoy, envoy/prometheus]
    resources:
      - name: internal
        dependsOn: [pki-resources]
        components:
          - envoy/proxy
          - envoy/nodeport
          - envoy/nodeport/dns
          - envoy/nodeport/flux-webhook
          - envoy/parameters
```

NodePort skips the LB controller and forwards via host ports. The
`/dns` and `/flux-webhook` sub-overlays open the additional NodePort
slots needed for in-cluster DNS and Flux push-mode webhooks. With
`gateway.<name>.node_ports` set, `/listeners` adds a second NodePort
Service for ListenerSet ports.

### Envoy on AWS (NLB)

```mermaid
flowchart LR
  client((Client))

  subgraph systemgateway[system-gateway]
    op[Envoy Gateway operator]
    gw[Gateway<br/>HTTPS]
    routes[HTTPRoutes from apps]
    svc[Service type=LoadBalancer<br/>+ NLB annotations]
    envoy[Envoy data-plane pods]
  end

  nlb[(AWS NLB<br/>target-type=ip)]
  lbc[(AWS LB Controller)]
  cert[(pki Certificate)]
  app[App workloads]

  client ==> nlb ==> envoy ==> app
  op -. provisions .-> svc & envoy
  gw -. classOf .-> op
  routes -. attach .-> gw
  cert -. TLS .-> gw
  svc -. pod IPs registered by .-> lbc -. provisions .-> nlb
```

```yaml
flux:
  - name: gateway
    install:
      components: [envoy, envoy/prometheus]
    resources:
      - name: external
        dependsOn: [pki-resources, lb-install]
        components:
          - envoy/proxy
          - envoy/loadbalancer
          - envoy/loadbalancer/aws-nlb
          - envoy/parameters
```

The aws-nlb overlay adds AWS LB Controller annotations so the
data-plane Service provisions an NLB with `target-type=ip`, sending
traffic straight to the Envoy pods with source IP preserved.

### Cilium driver

```mermaid
flowchart LR
  client((Client))

  subgraph systemgateway[system-gateway]
    gc[GatewayClass cilium]
    gw[Gateway<br/>HTTPS · LBIPAM-shared IP]
    routes[HTTPRoutes from apps]
  end

  subgraph kubesystem[kube-system]
    cil[Cilium agents<br/>L3/L4 + L7 dataplane]
  end

  cert[(pki Certificate)]
  app[App workloads]

  client ==> cil ==> app
  gw -. classOf .-> gc -. controller .-> cil
  gw -. programs .-> cil
  routes -. attach .-> gw
  cil -. LBIPAM assigns VIP .-> gw
  cert -. TLS .-> gw
```

Cilium is already the cluster dataplane (it's the CNI), so it
terminates and routes Gateway traffic directly — no Envoy Service in
the path, one hop shorter than the Envoy recipes.

```yaml
flux:
  - name: gateway
    install:
      components: [cilium]
    resources:
      - name: internal
        dependsOn: [pki-resources, cni-install]
        components: [cilium, cilium/fixed-ip]
        substitutions:
          gateway_name: internal
          gateway_class_name: cilium
          gateway_loadbalancer_ip: 10.5.1.10
```


### Forward auth

`gateway.forward_auth.enabled` puts a login in front of HTTPRoutes on the `internal` gateway. It needs the `envoy` driver, `identity.enabled`, `dns.private_domain`, and `policies.enabled`. Set `gateway.driver: envoy` on a cluster that defaults to `cilium`.

`dns.private_domain` MUST have two or more labels, such as `lab.test`. The login cookie covers the whole domain, and browsers refuse a cookie for a one-label domain such as `test`.

```yaml
gateway:
  driver: envoy
  forward_auth:
    enabled: true
identity:
  enabled: true
dns:
  private_domain: example.internal
```

With `identity.driver: oidc`, register a client `oauth2-proxy` with the redirect URI `https://auth.<dns.private_domain>/oauth2/callback` at your provider, and set `gateway.forward_auth.client_secret`.

A route opts in with a label.

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: my-app
  namespace: my-app
  labels:
    gateway.windsorcli.dev/forward-auth: "true"
spec:
  parentRefs:
    - name: internal
      namespace: system-gateway
      sectionName: web-https
  hostnames:
    - my-app.example.internal
  rules:
    - backendRefs:
        - name: my-app
          port: 80
```

Kyverno generates a `SecurityPolicy` and a `ReferenceGrant` for the route, and removes them with the label. The backend receives `X-Auth-Request-User`, `X-Auth-Request-Email`, and `X-Auth-Request-Groups`.

> [!IMPORTANT]
> A backend that trusts these headers MUST accept traffic only from the `internal` gateway pods, because any other pod can send the same headers.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: my-app
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: my-app
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: system-gateway
          podSelector:
            matchLabels:
              gateway.envoyproxy.io/owning-gateway-name: internal
```

The add-on is its own `flux:` system entry, `forward-auth`. `forward-auth-install` runs oauth2-proxy in `system-gateway` and creates the cookie Secret `oauth2-proxy-cookie` once. `forward-auth-resources` adds the `auth` HTTPRoute, the header rules on the `internal` Gateway, and the Kyverno policy. The client secret is in Secret `oauth2-proxy`.

## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `gateway_name` | `gateway-resources-external` or `gateway-resources-internal` is composed | `external` or `internal` -- the Gateway/EnvoyProxy/Certificate name this resources variant renders. Every resource and patch in the resources tier is parameterized by this one substitution, so both gateways share the same files. |
| `gateway_class_name` | always | Name of the `GatewayClass` the cluster Gateway references. Sourced from `gateway.driver` (`envoy` or `cilium`). |
| `gateway_domain` | `gateway-resources-external` or `gateway-resources-internal` is composed | Cert SAN and DNS target domain for this gateway. `dns.public_domain` for external, `dns.private_domain` for internal. Empty for a gateway that exists only to admit ListenerSets. |
| `gateway_tls_secret` | `gateway-resources-external` or `gateway-resources-internal` is composed | Secret the HTTPS listener serves. `<name>-web-tls` from the `certificate` component, or `<name>-supplied-tls` when `gateway.<name>.tls.cert` supplies the certificate. |
| `gateway_cert_issuer` | `certificate` is composed | TLS `ClusterIssuer` name: `public-acme`, `private-acme`, `private`, or `public-selfsigned`. The facet infers it per gateway unless `gateway.<name>.tls.issuer` sets it. |
| `gateway_dns_target` | `dns` is enabled and gateway-resources/dns is composed | Hostname/IP that external-dns publishes as this gateway's target. Resolves to `gateway.<name>.ip` when `load_balancer.enabled`, empty otherwise. |
| `gateway_loadbalancer_ip` | `lb-address` or `cilium/fixed-ip` is composed | Fixed IP this gateway advertises. Used in the cilium variant's `lbipam.cilium.io/ips` annotation, the `cilium-pool` block, and the envoy variant's `spec.addresses` patch. Sourced from `gateway.<name>.ip`. |
| `gateway_lb_scheme` | AWS platform, `envoy/loadbalancer/aws-nlb` is composed | `internet-facing` for external, `internal` for internal -- the internal gateway is never internet-facing, so this needs no ternary. |
| `gateway_redirect_port` | `gateway-resources-external` or `gateway-resources-internal` is composed | HTTPS port the `https-redirect` route's 301 targets. `443` for cloud/LB; docker-desktop's NodePort host-forward otherwise (`8443` internal, `8444` external). |
| `gateway_nodeport_http / gateway_nodeport_https` | this gateway's service type is `NodePort` | NodePort numbers for this gateway's data-plane Service. Internal: 30080 and `gateway.internal.node_port` (default 30443). External: 30081 and `gateway.external.node_port` (default 30444). |
| `gateway_listener_ports` | `gateway-resources-external` or `gateway-resources-internal` is composed | JSON array of Service ports for `gateway.<name>.node_ports`, sorted by listener port. Read only by `envoy/nodeport/listeners`. |
| `forward_auth_domain` | `forward-auth` is composed | `dns.private_domain`. oauth2-proxy serves `auth.<domain>` and sets its cookie on the domain. |
| `forward_auth_port` | `forward-auth` is composed | `:8443` on docker-desktop, else empty. |
| `forward_auth_issuer` / `forward_auth_backchannel_issuer` | `forward-auth` is composed | OIDC issuer URLs from `identity`. The backchannel URL applies to core Keycloak only. |

## Components — `gateway-install`

### `envoy`

_Enabled when `gateway.driver == 'envoy'`._

Helm release of `envoy-gateway` in `system-gateway`. Installs the Envoy Gateway operator only (chart CRD install is skipped). Per-gateway data-plane config (`EnvoyProxy`, LB/nodeport annotations) lives in the resources tier, not here -- it's a custom resource the controller reconciles, and only the resources tier supports the external/internal named variants needed to configure two EnvoyProxy objects independently.

### `envoy/prometheus`

_Enabled when envoy driver._

Adds the Envoy Gateway operator's PodMonitor + the Envoy data-plane's ServiceMonitor.

### `install/cilium`

_Enabled when `gateway.driver == 'cilium'`._

Installs the Gateway API CRDs and a `GatewayClass` referencing the `cilium` controller. The Cilium HelmRelease itself is owned by the `cni` add-on (see option-cni's `cilium/gateway` component). Operator references this as `components: [cilium]` under `gateway-install`.

## Components — `gateway-resources`

### `certificate`

_Enabled when this gateway serves `web-https` AND `gateway.<name>.tls.cert` is not set._

cert-manager `Certificate` for `${gateway_domain}` and `*.${gateway_domain}` from `${gateway_cert_issuer}`, written to the `${gateway_name}-web-tls` Secret. With a supplied certificate the facet places a `kubernetes.io/tls` Secret named `${gateway_name}-supplied-tls` in `system-gateway` instead, and renewal is manual.

### `envoy/base`

_Enabled when envoy driver._

Named so it sorts ahead of every other `envoy/*` component, which patch the `EnvoyProxy` it creates and apply in sorted order when several facets contribute to one gateway. The self-contained `EnvoyProxy` resource (`${gateway_name}`) referenced from the Gateway via `spec.infrastructure.parametersRef` (see `envoy/parameters`). Carries the digest-pinned proxy image (Kyverno requires pinned images); the loadbalancer/nodeport components layer the envoyService Service config in. The EnvoyGateway helm config keeps no default proxy patch, so this resource is authoritative.

### `envoy/loadbalancer`

_Enabled when envoy driver AND this gateway's service type is `LoadBalancer`._

Patches this gateway's `EnvoyProxy` so the data-plane Service is `type: LoadBalancer`, with no fixed IP -- correct for cloud LB controllers, which auto-assign. Cloud-specific annotation patches (aws-nlb / azure) and the address-pinning components merge on top.

### `envoy/loadbalancer/kube-vip-ip` and `envoy/loadbalancer/metallb-ip`

_Enabled when envoy driver AND this gateway's service type is `LoadBalancer` AND kube-vip or MetalLB runs AND the gateway has an address._

Pins this gateway's data-plane Service to its address with the driver's annotation, `kube-vip.io/loadbalancerIPs` or `metallb.io/loadBalancerIPs`. The address is `gateway.<name>.ip`, else the pool address. Cloud platforms never apply these, since their LB controller assigns the address.

### `envoy/loadbalancer/cilium-ip`

_Enabled when envoy driver AND this gateway's service type is `LoadBalancer` AND Cilium provides the pool addresses._

Pins this gateway's data-plane Service to `gateway.<name>.ip` with the `lbipam.cilium.io/ips` annotation.

### `envoy/loadbalancer/aws-nlb`

_Enabled when envoy driver AND platform is AWS AND `load_balancer.mode == 'loadbalancer'`._

Adds NLB annotations onto the Envoy data-plane Service so the AWS Load Balancer Controller provisions an NLB with target-type=ip. Traffic reaches Envoy pods directly, source IP preserved. Scheme comes from `gateway_lb_scheme`.

### `envoy/loadbalancer/azure`

_Enabled when envoy driver AND platform is Azure AND the internal gateway._

Adds Azure ILB annotations so the Envoy data-plane Service provisions an internal load balancer (subnet-bound, no public IP). Always applied for internal -- AKS's CCM gives the external gateway a public LB by default, no annotation needed there.

### `envoy/loadbalancer/gcp`

_Enabled when envoy driver AND platform is GCP AND the internal gateway._

Adds the GKE internal load balancer annotation (`networking.gke.io/load-balancer-type: Internal`) so the Envoy data-plane Service gets an internal load balancer. Applied only to the internal gateway, since GKE's CCM gives the external gateway a public one by default.

### `envoy/loadbalancer/hcloud-lb`

_Enabled when envoy driver AND platform is Hetzner._

Hetzner-specific annotations so hcloud cloud-controller-manager provisions a Hetzner Cloud Load Balancer for the type=LoadBalancer Service.

### `cilium/loadbalancer/hcloud-lb`

_Enabled when cilium driver AND platform is Hetzner._

Sets the hcloud cloud-controller-manager annotations on the Gateway's `spec.infrastructure`, so the Service Cilium creates gets a Hetzner Cloud Load Balancer.

### `envoy/nodeport`

_Enabled when envoy driver AND this gateway's service type is `NodePort`._

Patches this gateway's `EnvoyProxy` so the data-plane Service is `type: NodePort` on the ports from `gateway_nodeport_http` and `gateway_nodeport_https`. Used on single-node clusters, behind an upstream load balancer, and on local clusters with no LoadBalancer provider.

### `envoy/nodeport/docker-desktop`

_Enabled when envoy/nodeport AND `workstation.runtime == 'docker-desktop'`._

Adds ClusterIP-reachable entries for this gateway's host-published ports (`gateway_host_https_port` and `gateway_host_http_port`: 8443/8080 internal, 8444/8081 external) to the data-plane Service. Lets in-cluster callers reach workstation-domain hostnames at the same port a browser would.

### `envoy/nodeport/dns`

_Enabled when envoy/nodeport AND internal gateway._

Opens an additional NodePort for the cluster's private DNS resolver (UDP/TCP 53). Lets a workstation point at the host's IP for `*.<dns.private_domain>` resolution. Internal-only, since DNS is a utility surface.

### `envoy/nodeport/flux-webhook`

_Enabled when envoy/nodeport AND internal gateway AND `gitops.mode == 'push'`._

Opens an additional NodePort for the Flux notification-controller webhook (port 9292). Internal-only, since the webhook receiver is a utility surface.

### `envoy/nodeport/listeners`

_Enabled when envoy/nodeport AND `gateway.<name>.node_ports` is not empty._

Adds the `${gateway_name}-listeners` NodePort Service, which selects this gateway's Envoy pods and takes its port list from `gateway_listener_ports`. Each `gateway.<name>.node_ports` entry becomes one TCP port. The target is Envoy's container port: the listener port itself from 1024 up, or the listener port plus 10000 below that. On docker-desktop each listener port is also published as a host port on the first node's container.

### `resources/cilium`

_Enabled when `gateway.driver == 'cilium'` AND no cloud LB controller owns the IP._

Patches this Gateway with the `lbipam.cilium.io/sharing-key: ${gateway_name}` and sharing-cross-namespace annotations. Operator references this as `components: [cilium]` under `gateway-resources`.

### `cilium/fixed-ip`

_Enabled when cilium driver AND `gateway.<name>.ip` is set._

Adds `lbipam.cilium.io/ips: ${gateway_loadbalancer_ip}` to pin the gateway's address.

### `cilium-pool`

_Enabled when Cilium provides the LoadBalancer addresses AND this gateway is a LoadBalancer with `gateway.<name>.ip`._

Cluster-scoped `CiliumLoadBalancerIPPool` (`gateway-${gateway_name}`) holding only `${gateway_loadbalancer_ip}/32`.

### `envoy/parameters`

_Enabled when envoy driver._

Patches this Gateway's `spec.infrastructure.parametersRef` to point at its own `EnvoyProxy` (`${gateway_name}`), so the data-plane Service is configured per gateway rather than through the controller-global EnvoyGateway default. Cilium gateways don't use the `EnvoyProxy` resource.

### `envoy/default-404`

_Enabled when envoy driver AND this gateway serves `web-https`._

Catch-all `HTTPRoute` (`default-404-${gateway_name}`) returning a 404 directResponse for any request that doesn't match a real app's HTTPRoute, via a shared `HTTPRouteFilter` referenced by both gateways. Cilium clusters don't ship this (the Envoy-specific CRD isn't available there).

### `envoy/default-404/external-dns`

_Enabled when envoy driver AND this gateway serves `web-https` AND its domain is set._

Adds the `external-dns.alpha.kubernetes.io/hostname` annotation to the 404 catch-all route so external-dns publishes the gateway hostname for the bare domain (not just per-app HTTPRoutes).

### `dns`

_Enabled when internal gateway AND `dns.private_domain` is set._

Patches the internal Gateway with `external-dns.alpha.kubernetes.io/target: ${gateway_dns_target}` and adds UDPRoute / TCPRoute listeners on port 53 for in-cluster DNS service exposure. Always internal -- CoreDNS is a utility surface, never internet-facing.

### `pdns-api`

_Enabled when internal gateway AND `gateway.driver` is not `cilium` AND `dns.private.driver: pdns` AND `dns.private.pdns.api.expose: true`._

Adds a TCP listener on port 8443 to the internal Gateway that admits TCPRoutes from `system-dns`.

### `lb-address`

_Enabled when `load_balancer.enabled: true` AND `gateway.<name>.ip` is set._

Patches this Gateway's `spec.addresses` to pin a fixed IPAddress (`${gateway_loadbalancer_ip}`). Skipped when no LB is enabled (NodePort mode picks node IP at apply time).

### `flux-webhook`

_Enabled when internal gateway AND `gitops.mode == 'push'`._

Adds an HTTP listener on port 9292 to the internal Gateway for the Flux notification-controller webhook. Paired with `envoy/nodeport/flux-webhook` on nodeport-mode clusters. Always internal -- the webhook receiver is a utility surface.

### `allowed-listeners`

_Enabled when this gateway's service type is `LoadBalancer`, or `gateway.<name>.node_ports` is not empty._

Sets `spec.allowedListeners` to a `Selector` on the label `gateway.windsorcli.dev/${gateway_name}: "true"`, so `ListenerSet` resources in namespaces with that label attach their listeners to this Gateway's address. A NodePort gateway without `node_ports` does not get it, because no Service carries a ListenerSet port to its node ports.

### `no-web-https`

_Enabled when `gateway.<name>.https` is `false`._

Removes the `web-https` listener so a `ListenerSet` can take port 443. `web-http` and its redirect stay.

### `forward-auth`

_Enabled when `gateway.forward_auth.enabled` is `true`._

`oauth2-proxy` is the Helm release and cookie Secret Job. `oauth2-proxy/keycloak` sends token, key, and userinfo calls to Keycloak in the cluster and admits users with an unverified email; it applies with `identity.driver: keycloak`. `gateway` is the `auth` HTTPRoute and `ClientTrafficPolicy`. `policy` is the Kyverno `GeneratingPolicy`.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `identity` | `gateway.forward_auth.enabled: true` | oauth2-proxy logs users in at the identity provider. |
| `policy-install` | `gateway.forward_auth.enabled: true` | Kyverno generates the route policies. |
| `pki-install` | always | gateway-resources needs cert-manager CRDs reconciling so each Gateway's `Certificate` can be issued before the Gateway is admitted. |
| `lb-install` | `load_balancer.controller_required: true` (e.g., metallb-driven clusters; AWS via aws-lb-controller) | The LB controller must be live so the data-plane Service can get an external IP. |
| `dns` | `dns.enabled: true` | external-dns must be reconciling so each gateway's hostname is published when it comes up. |
| `cni` | `gateway.driver == 'cilium'` (declared by option-gateway as a cross-stack merge into option-cni) | Cilium's Gateway controller needs the Gateway API CRDs from gateway-install before its operator starts watching. |


## See also

- [contexts/_template/facets/option-gateway.yaml](../../contexts/_template/facets/option-gateway.yaml) for the canonical wiring.
- [contexts/_template/facets/platform-aws.yaml](../../contexts/_template/facets/platform-aws.yaml) for the NLB merge on the AWS path.
- [contexts/_template/facets/platform-azure.yaml](../../contexts/_template/facets/platform-azure.yaml) for the Azure ILB merge on the private-access path.
- Related add-ons: [pki](../pki/) (gateway certificate), [lb](../lb/) (data-plane Service LB), [dns](../dns/) (external-dns publication), [cni](../cni/) (cilium driver).
