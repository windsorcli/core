---
title: Identity
description: Cluster identity provider (SSO) — hosted Keycloak or an external OIDC issuer.
---

The cluster identity provider (SSO). `identity.driver: keycloak` (default) hosts
Keycloak in-cluster — the operator plus a single `Keycloak` server backed by its
own CloudNativePG database, reachable at `keycloak.${keycloak_domain}` through the
gateway. `identity.driver: oidc` hosts nothing and points consumers at an
external issuer (`identity.oidc.issuer`).

Either way, `identity` exposes an effective issuer and realm that SSO consumers
read; consumers opt in with their own switch (e.g. `observability.grafana.sso`)
and never name Keycloak. This page covers the hosted `keycloak` driver.

Keycloak has no first-party Helm chart, so the operator's Deployment/RBAC is
vendored verbatim (`install/keycloak-operator/operator.yaml`) and its CRDs are
vendored through the `crds:` layer (`kustomize/crds/keycloak-26.7.0`). Both come
from the same `keycloak-k8s-resources` release and are kept in lockstep by
`kustomize/crds/sources.yaml`. The operator does not manage its own CRDs.

## Architecture

```mermaid
flowchart LR
  flux[Flux helm/kustomize controllers]

  subgraph systemidentity[system-identity]
    operator_pod[Keycloak Operator Deployment]
    keycloak_cr[Keycloak CR]
    keycloak_sts[Keycloak StatefulSet<br/>provisioned by operator]
    keycloak_svc[Service<br/>keycloak-service :8443 / :8080]
    cert[Certificate<br/>keycloak-tls]
    pg_cluster[CNPG Cluster<br/>keycloak-db]
    pg_svc[Service<br/>keycloak-db-rw :5432]
  end

  gateway[[external Gateway<br/>system-gateway]]
  users[Browser / OIDC clients]

  flux ==> operator_pod
  operator_pod -.watches.-> keycloak_cr
  keycloak_cr -.creates.-> keycloak_sts
  keycloak_sts --> keycloak_svc
  cert -.mounted.-> keycloak_sts
  keycloak_sts -->|JDBC / TLS| pg_svc
  pg_svc --- pg_cluster
  users -->|HTTPS| gateway
  gateway -->|HTTPS :8443| keycloak_svc
```

The gateway terminates client TLS and opens a second TLS connection to Keycloak
on port 8443. A `BackendTLSPolicy` makes the gateway verify Keycloak's
certificate, issued by the cluster CA, against the `cluster-ca` ConfigMap.
In-cluster clients keep plain HTTP on port 8080. Keycloak trusts the proxy's
`X-Forwarded-*` headers for the external scheme and host.

## Recipes

### Reach the admin console

Outside dev, the operator generates a temporary admin in the `keycloak-initial-admin`
secret on first boot:

```sh
windsor exec -- kubectl -n system-identity get secret keycloak-initial-admin \
  -o jsonpath='{.data.username}' | base64 -d
windsor exec -- kubectl -n system-identity get secret keycloak-initial-admin \
  -o jsonpath='{.data.password}' | base64 -d
```

In dev the console admin is a known default (`admin` / `admin-password`), the same
password as the seeded SSO admin user. To set a known admin anywhere, or override the
dev default, set `identity.keycloak.admin` (the password takes a `${secret(...)}`
reference or a literal):

```yaml
identity:
  enabled: true
  keycloak:
    admin:
      username: admin
      password: ${secret("MyVault", "keycloak-admin", "password")}
```

The operator honors `bootstrapAdmin` only at initial cluster creation, so this
seeds the first admin — it does not rotate an existing one.

Open `https://keycloak.${keycloak_domain}` and sign in. On docker-desktop the
gateway is forwarded to a non-standard host port (e.g.
`https://keycloak.<domain>:8443`); Keycloak resolves its own scheme/port from the
request, so links stay on that port.

### Hostname / base URL

Keycloak bakes its external URL into every redirect and issuer, and it can't infer
the gateway's external port (that lives outside the cluster; the proxy only forwards
a standard one). The facet derives the base URL from the domain and the gateway
exposure: `https://keycloak.<domain>` on loadbalancer/cloud (`:443`), and
`https://keycloak.<domain>:8443` on docker-desktop (its NodePort host-forward).

Override for anything else — a plain-NodePort Talos VM on `:30443`, or a fixed
canonical production URL:

```yaml
identity:
  enabled: true
  keycloak:
    hostname: https://sso.example.com
```

### Server image: stock (default) vs. optimized

By default the stock Keycloak image runs with `startOptimized: false`, so it runs
its build step at each boot (a one-time cost per pod start) against the Postgres
backend. For faster, production-grade startup, pre-build an optimized image
(`kc.sh build --db=postgres …`), push it digest-pinned to your registry, and set:

```yaml
identity:
  enabled: true
  keycloak:
    image: registry.example.com/keycloak-optimized:26.7.0@sha256:<digest>
```

A set `image` is assumed pre-built, so the operator starts it with `--optimized`.
It must be digest-pinned — `system-identity` is policy-managed (Kyverno
`require-image-digest`).

### High availability

`topology: ha` scales the stack out — Keycloak runs 2 replicas (the operator wires
Infinispan clustering across them) on a 3-instance Postgres cluster (primary +
replicas with automatic failover). `single-node` and `multi-node` keep both at 1.

```yaml
topology: ha
identity:
  enabled: true
```

### Platform realm

Enabling Keycloak also creates a `platform` realm (apps never live in `master`).
It ships a security baseline: `sslRequired: external`, brute-force detection, a
`length(12) and notUsername and notEmail` password policy, and short access-token
plus bounded SSO-session lifetimes.

It also creates the admin group (`identity.admin_group`, default `platform-admins`) mapped to the realm-management
`realm-admin` role, the one place to grant realm administration. Core creates
the group; its members are deployment-specific and are not managed in git.

Rename the realm to fit an existing naming convention:

```yaml
identity:
  enabled: true
  keycloak:
    realm: corp
```

The `keycloak-realm` Job applies the realm with
[keycloak-config-cli](https://github.com/adorsys/keycloak-config-cli). It runs after the
server is up, and Flux recreates it whenever the realm definition or one of its values
changes. Each run brings Keycloak in line with git: it creates the realm on the first run,
updates the settings, groups, and clients that git defines, and deletes a client or group
that it created earlier and git no longer defines. Users and anything else created
in-console stay in place. The run also takes over a realm that already exists, so a realm
from an earlier import keeps its users.

### Grafana single sign-on

Core infers SSO: with a cluster identity provider and Grafana both enabled, Grafana
authenticates against the platform realm, with no per-app flag. Core adds a `grafana`
client to the platform realm as a public client that uses PKCE (S256), so no client
secret exists anywhere. The client carries a mapper that puts the `platform-admins`
group into the token, which Grafana maps to the Admin role.

For an external OIDC provider (`identity.driver: oidc`), register Grafana at the provider
as a public client with PKCE (S256) enabled. The redirect URI is
`https://grafana.<domain>/login/generic_oauth` and the client ID is `grafana`. No secret
is configured on either side:

```yaml
identity:
  enabled: true
  driver: oidc
  oidc:
    issuer: https://sso.example.com/realms/platform
```

Some providers require a confidential client for server-side web apps. Register Grafana as
a confidential client there and supply its secret, which Grafana then sends with PKCE:

```yaml
observability:
  grafana:
    client_secret: ${secret("MyVault", "grafana-oidc", "clientSecret")}
```

`observability.grafana.client_secret` applies to the `oidc` driver only. The hosted
Keycloak client stays public.

In dev mode the platform realm seeds standard users so local SSO works out of the box
across every consumer (Grafana and any future one): **`dev-admin` / `admin-password`** (in
`platform-admins` → admin) and **`dev-viewer` / `viewer-password`** (no group → read-only), so you
can see the role mapping take effect. Neither name collides with the local `admin` account
consumers reserve for themselves. The `dev-admin` password is shared with the Keycloak console
admin and is overridable through `identity.keycloak.admin.password`. Grafana also uses
`auto_login` in dev, so clicking it goes straight to the SSO login. None of this is created
outside dev.

Opt out or override the role mapping:

```yaml
observability:
  grafana:
    # sso: false                                              # opt out of SSO
    role_attribute_path: "contains(groups[*], '/platform-admins') && 'Admin' || 'Viewer'"
```

### API-server (kubectl) single sign-on

`cluster.oidc.enabled: true` turns on kube-apiserver OIDC. With the hosted `keycloak`
driver, the issuer and a fixed `kubernetes` client are inferred from this realm, so
no `issuer_url`/`client_id` is needed:

```yaml
identity:
  enabled: true
cluster:
  oidc:
    enabled: true
```

The client is public (PKCE, no secret) — pair it with a `kubectl` OIDC login plugin
(e.g. `kubelogin`) pointed at this realm. Override `issuer_url`/`client_id` to bypass
inference, e.g. to point at a different realm or an already-existing client.

OIDC only authenticates. `cluster.oidc.admin_group` binds one group, as it appears in the
groups claim, to `cluster-admin`. The binding needs no identity add-on, so a cluster whose
`issuer_url` points at another cluster's Keycloak can set it too:

```yaml
cluster:
  oidc:
    enabled: true
    issuer_url: https://keycloak.example.com/realms/platform
    client_id: kubernetes
    admin_group: /platform-admins
    public_ca: true
```

In `dev` with the hosted Keycloak, `admin_group` defaults to `/platform-admins`, so the seeded
`dev-admin` user is a cluster admin after login.

The kube-apiserver verifies an explicit `issuer_url` against the pki CA and `pki.trusted_cas`.
Set `public_ca: true` when the issuer has a publicly trusted certificate, such as Let's Encrypt,
to verify it against system roots instead.

### External identity provider

Point the cluster at an issuer you already run — a remote Keycloak, or any OIDC
provider — instead of hosting one. Nothing is deployed in `system-identity`;
consumers read the external issuer and use a public PKCE client registered at the
provider (see Grafana single sign-on). The login button label is
`identity.display_name` (default `SSO`); endpoints derive from the issuer's standard
OIDC path — override under `identity.oidc` if the provider differs:

```yaml
identity:
  enabled: true
  driver: oidc
  display_name: Acme SSO
  oidc:
    issuer: https://sso.corp/realms/platform
    # auth_url / token_url / userinfo_url  # only if the provider's paths are non-standard
```

### Declarative clients

Core adds an OIDC client to the platform realm per opted-in consumer, from a
per-consumer folder under `clients/` (Grafana, kubectl today). The realm is a set of YAML
fragments in the `keycloak-realm` ConfigMap: `realm.yaml` from `keycloak/realm`, plus one
`client-<name>.yaml` per enabled consumer. The Job's `merge` init container joins the fragments
into one realm, appending their lists, and the `import` init container applies the result
with keycloak-config-cli.

A fragment reads values such as the realm name or a redirect URI as `$(env:NAME)`, and
the component sets `NAME` in the Job's env from a Flux variable. A changed value then
changes the Job spec, so Flux recreates the Job. A Flux variable written straight into a
fragment changes no hash and MUST NOT be used.

Other blueprints declare clients in `identity.clients`. The facet passes the map to the Job
as JSON, and `merge` renders it as one more fragment. The `secrets` container then writes
Secret `<client-id>-oidc` into each confidential client's namespace, which MUST grant the
`keycloak-realm` ServiceAccount access. The
[Keycloak guide](../../docs/guides/identity/keycloak.md#clients-for-other-blueprints) has the Role.

The Job signs in as the master-realm bootstrap admin: `keycloak-bootstrap-admin` when
`identity.keycloak.admin` is set or in dev, otherwise the operator's
`keycloak-initial-admin`.

## Security

- **Database in transit.** Keycloak connects to Postgres with `sslmode=verify-full`,
  importing CNPG's generated CA into its truststore, so the server certificate and the
  `keycloak-db-rw` hostname are verified (TLS 1.3). Postgres authenticates Keycloak by
  password over that channel.
- **Ingress is HTTPS-only.** The gateway 301-redirects plain HTTP, and the Keycloak
  route attaches to the HTTPS listener only. On the Cilium gateway driver,
  `keycloak/cilium` further restricts Keycloak ingress to the gateway proxy via
  CiliumNetworkPolicy.
- **Admin credentials.** The operator generates a temporary admin by default; supply
  your own via `identity.keycloak.admin` (see Recipes). `bootstrapAdmin` seeds the
  initial admin only, not a rotation path.
- **Realm baseline.** The platform realm enforces `sslRequired: external`, brute-force
  detection, and a `length(12) and notUsername and notEmail` password policy, with
  short access tokens and bounded SSO sessions. Realm administration is granted through
  the `platform-admins` group (`realm-admin`), not by handing out the master admin.
- **Client secrets.** Grafana registers as a public client with PKCE, so no client secret
  exists for it. A public client cannot authenticate the Grafana server to the provider; the
  authorization code is bound to the login session by the PKCE verifier instead. Some
  external providers restrict or disallow public clients; for those, set
  `observability.grafana.client_secret` to use a confidential client.
- **Secret writes.** Only the `secrets` container mounts the `keycloak-realm` ServiceAccount
  token. The ServiceAccount has no ClusterRole, so it writes a Secret only where a namespace
  grants it.
- **Images.** `system-identity` is policy-managed (Kyverno `require-image-digest`); the
  operator, server, Postgres, and realm Job images are all digest-pinned. Core builds the
  realm Job's keycloak-config-cli image from Wolfi packages (`images/keycloak-config-cli`).


## Components

### `keycloak-operator`

_Enabled when `identity.driver == 'keycloak'`._

Keycloak Operator (Deployment + RBAC) in `system-identity`, vendored verbatim from keycloak-k8s-resources. Reconciles `Keycloak` custom resources; installs no server by itself. CRDs are applied separately by the `crds:` layer.

### `keycloak`

_Enabled when `identity.driver == 'keycloak'`._

The `Keycloak` server CR and its `keycloak-tls` serving certificate from the `private` ClusterIssuer. Keycloak serves HTTPS on 8443 and HTTP on 8080, and stores realms in the `keycloak` database.

### `keycloak/realm`

_Enabled when `identity.driver == 'keycloak'`._

The platform realm (name from `identity.keycloak.realm`, default `platform`) and the `keycloak-realm` Job that applies it with keycloak-config-cli: a security baseline (sslRequired, brute-force detection, password policy, token/session lifetimes), a `platform-admins` group mapped to `realm-admin`. Consumers target this realm by name.

### `keycloak/realm/clients/grafana`

_Enabled when identity + Grafana both enabled (`grafana.sso != false`)._

Adds the `grafana` OIDC client fragment to the platform realm. The client is public with PKCE (S256), so it has no secret. One folder per consumer under `realm/clients/`.

### `keycloak/realm/clients/kubernetes`

_Enabled when `cluster.oidc.enabled == true`._

Adds the `kubernetes` OIDC client fragment (public, PKCE) to the platform realm for kube-apiserver token validation. `cluster.oidc.issuer_url`/`client_id` are auto-inferred from this realm when unset, so enabling identity plus `cluster.oidc.enabled: true` needs no manual issuer/client config.

### `keycloak/realm/dev-user`

_Enabled when `dev == true`._

Dev-only fragment seeding standard platform-realm users so local SSO works out of the box: `dev-admin` / `admin-password` (in `platform-admins` → admin everywhere) and `dev-viewer` / `viewer-password` (no group → read-only). Neither name collides with a consumer's reserved local admin. Passwords satisfy the realm's length(12) policy. Never applied outside dev.

### `oidc-admin`

_Enabled when `cluster.oidc.enabled == true` and `cluster.oidc.admin_group` resolves, from the Talos facet._

`ClusterRoleBinding` `oidc-cluster-admins` mapping `cluster.oidc.admin_group` to `cluster-admin`, in the `identity-resources-oidc-admin` tier.

### `keycloak/gateway`

_Enabled when `gateway.enabled == true`._

HTTPRoute publishing `keycloak.${keycloak_domain}` through `${keycloak_gateway_name}`, the public route target (the external gateway when it exists, otherwise the internal one), to port 8443 of the operator-managed `keycloak-service`. Ships the `BackendTLSPolicy` that verifies `keycloak-service.system-identity.svc` against the cluster CA.

### `keycloak/gateway/public-paths`

_Enabled when the login route binds to the external gateway._

Limits the login route on the external gateway to `/realms/${keycloak_realm}`, `/resources/` and `/.well-known/`, so the admin console and the master realm stay off the public hostname. Unmatched paths get the gateway's 404.

### `keycloak/gateway-admin`

_Enabled when the internal gateway exists._

HTTPRoute publishing `keycloak-admin.${private_domain}` through the internal gateway, so the admin console is reachable only on the private network. It never falls back to the external gateway.

### `keycloak/cilium`

_Enabled when `gateway.driver == 'cilium'`._

CiliumNetworkPolicy restricting Keycloak ingress to the gateway proxy. Cilium-enforced, so gated on the Cilium gateway driver.

### `keycloak/admin`

_Enabled when `identity.keycloak.admin.password` set, or `dev == true`._

Points the `Keycloak` CR at the `keycloak-bootstrap-admin` secret via `spec.bootstrapAdmin`, instead of the operator's auto-generated temporary admin. The password is the supplied one, or in dev a known default shared with the SSO admin user. Honored only at initial cluster creation.

### `keycloak/prometheus`

_Enabled when `telemetry.metrics.enabled: true`._

JSON6902 patch enabling Keycloak's own server and user-event metrics (`metrics-enabled`, `event-metrics-user-enabled`) and the operator's native `spec.serviceMonitor`, so Prometheus scrapes the management-interface `/metrics` endpoint with no hand-rolled ServiceMonitor needed. Also ships a hand-rolled `PodMonitor` for the `keycloak-db` CloudNativePG cluster's own postgres-exporter metrics -- CNPG's `Cluster.spec.monitoring.enablePodMonitor` convenience field is deprecated upstream, so this cluster is scraped the same way fluent-bit's ServiceMonitor is hand-rolled elsewhere. Without it, the CloudNativePG dashboard's namespace/cluster template variables (which query `cnpg_collector_up`) never discover this cluster.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `database` | `identity.driver == 'keycloak'` | Keycloak stores realm data in PostgreSQL; the CloudNativePG operator (database addon) must exist before its `Cluster` CR applies. |
| `identity-resources-database` | `identity.driver == 'keycloak'` | The `Keycloak` server CR waits for the CloudNativePG `Cluster` to report Ready; a server started without a database exits 1 and repeats its whole Quarkus build on restart. |
| `gateway-resources` | `gateway.enabled == true` | The shared Gateway must exist before the Keycloak HTTPRoute attaches to it. |


## See also

- [contexts/_template/facets/addon-identity.yaml](../../contexts/_template/facets/addon-identity.yaml) for the canonical wiring.
- [kustomize/crds/sources.yaml](../crds/sources.yaml) for the vendored operator + CRD versions.
- Related add-ons: [database](../database/) (backing Postgres), [gateway](../gateway/) (ingress + TLS).
