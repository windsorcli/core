# Fleet CA

A fleet of Windsor clusters needs to trust certificates that another
cluster's `private` ClusterIssuer signs. The first consumer is a
`pdns-remote` writer that calls a `pdns` cluster's API over TLS. Today the
writer trusts the serving cluster by listing that cluster's CA in
`pki.trusted_cas`. That works, but someone copies the CA by hand, a
rebuilt serving cluster regenerates its CA and every writer fails TLS
without warning, and each listed CA can sign any name.

This plan compares two ways to share one root across the fleet and
recommends the second.

## How the cluster CA works today

The `pki/ca` Terraform stack produces the cluster CA in one of three
ways:

- With `pki.ca` unset, it generates a P-256 key and a self-signed
  certificate.
- With `pki.ca.cert` alone, it keeps the generated key and uses the
  certificate a site PKI signed from the stack's `csr` output. The
  `cert_matches` precondition fails when the certificate does not match
  the key.
- With `pki.ca.cert` and `pki.ca.key`, it uses the supplied CA.

The `addon-private-ca` facet writes the stack's `cert` and `key` outputs
to the `private-ca-keypair` Secret in `system-pki`, which backs the
`private` ClusterIssuer. It writes `cert` alone to `private-ca-trust-cert`
in `system-pki-trust`. trust-manager publishes that Secret as the
`private-ca` Bundle, along with the default CAs and `pki.trusted_cas`,
and as the `cluster-ca` Bundle that `BackendTLSPolicy` reads. Talos
writes `cert` and `pki.trusted_cas` to `/var/kubernetes/oidc-ca.crt` for
the API server's OIDC client.

The CoreDNS etcd in `system-dns` uses `private` certificates for peer,
server, and client auth, and trusts the `ca.crt` that cert-manager writes
into each Secret. Every cluster issues the same `etcd-client` common
name. The Kubernetes etcd and the Talos API use separate CAs that Talos
generates, so this plan does not affect them.

## Option A: the same `pki.ca` on every cluster

Setting the same `pki.ca.cert` and `pki.ca.key` in every context already
gives fleet trust with no code change. Each cluster's bundle holds the
shared CA, so each cluster trusts every other cluster's certificates.
A rebuilt cluster reads the same key from `values.yaml`, so consumers
keep working.

The cost is the shared key itself. It sits in `private-ca-keypair` on
every cluster, in every context's secrets, and in every `pki` stack's
Terraform state through the `key` output. A user who can read Secrets in
`system-pki` on any one cluster can mint a certificate for any name that
every cluster accepts:

- an `etcd-client` certificate that another cluster's CoreDNS etcd
  accepts, because that etcd trusts the shared CA as its `ca.crt`
- a certificate for another cluster's OIDC issuer host, which that
  cluster's API server accepts through `oidc-ca.crt`
- a certificate for a `*.svc.cluster.local` name, which every cluster
  uses for its own services

Rotation is fleet-wide. A new key changes every cluster's issuer at once,
and cert-manager does not reissue existing certificates when the
issuer's key changes, so each cluster needs a forced renewal. The old CA
has to stay in `pki.trusted_cas` everywhere until every certificate is
reissued. Changing `oidc-ca.crt` also applies a new machine config to
every control plane node.

## Option B: per-cluster intermediate under an offline root

An operator keeps one fleet root and its key outside Windsor. Each
cluster's `pki.ca` holds an intermediate that the root signed, through
either path that exists today:

- The operator signs the cluster's `csr` output and sets `pki.ca.cert`.
  The intermediate key stays in that cluster's `pki` state.
- The operator generates the intermediate key and certificate offline
  and sets both `pki.ca.cert` and `pki.ca.key` from the context's
  secrets.

Each cluster's trust bundle holds the root, so every cluster trusts
every other cluster's intermediate. A compromised cluster exposes only
its own intermediate key. Windsor distributes no CRL, so the other
clusters keep trusting that intermediate until it expires. The operator
SHOULD sign intermediates for a short validity, such as one year, which
makes re-signing a routine task.

When signing, the operator SHOULD add name constraints that limit each
intermediate to that cluster's own private domain. The cluster names that
the fleet serves to other clusters, such as the pdns API, MUST use that
domain. Constraints cannot separate `cluster.local` names across
clusters, so in-cluster mTLS MUST trust the cluster's intermediate
instead of the root.

## Rotation and rebuild

| Event | Today | Option A | Option B |
|---|---|---|---|
| Rebuild that keeps `pki` state | No change | No change | No change |
| Rebuild that loses `pki` state | New CA; consumers fail until it is re-pasted | No change | Offline key: no change. CSR path: `cert_matches` stops the apply until the operator signs the new CSR; consumers do not change |
| Rotate one cluster | Re-paste into every consumer | Not possible alone | Sign a new intermediate; consumers do not change |
| Rotate the root | n/a | Every cluster at once | Rare; add the new root through `pki.trusted_cas` fleet-wide, then reissue intermediates |
| One cluster compromised | Consumers of that CA exposed | Whole fleet exposed | Names within that cluster's constraints, until its intermediate expires |

A new intermediate needs a forced renewal of that cluster's certificates,
as a CA change does today.

## Recommendation

Adopt option B with one new key, `pki.ca.root`. Windsor never holds the
root key, and the existing CSR and bring-your-own paths carry the
intermediate.

```yaml
pki:
  ca:
    cert: <intermediate signed by the fleet root>
    key: <intermediate key, optional>
    root: <fleet root certificate>
```

`pki.ca.root` is the root that `pki.ca.cert` chains to. It requires
`pki.ca.cert`, because a generated self-signed CA has no root.

The changes are:

- `pki/ca` Terraform takes a `root` input. It reads `cert` and `root`
  with the `tls_certificate` data source and fails a precondition when
  the intermediate's issuer does not match the root's subject. It
  removes the root from the issuer chain and outputs it as `root`.
- The facet writes `cert` (the intermediate chain without the root) to
  `private-ca-keypair`, so the `ca.crt` that cert-manager writes in
  issued Secrets is the intermediate. CoreDNS etcd then trusts only its
  own cluster.
- The facet writes `root` to `private-ca-trust-cert` when it is set. The
  `private-ca` and `cluster-ca` Bundles keep their sources, and every
  workload that mounts the bundle trusts the fleet.
- `config-talos` writes `root` to `oidc-ca.crt` in place of `cert`.
- A `requires:` rule rejects `pki.ca.root` without `pki.ca.cert`.
- `pdns-remote` writers drop the serving cluster's CA from
  `pki.trusted_cas`. `pki.trusted_cas` stays for corporate roots and for
  root rotation.
- `kustomize/pki/README.md` and the facet tests cover the fleet recipe.

The ClusterIssuer, the Bundles, and the Kyverno `inject-private-ca`
policy do not change.

Terraform does not sign intermediates. `tls_locally_signed_cert` stores
`ca_private_key_pem` in state, and with the `kubernetes` backend that
state is a Secret inside the cluster, so the root key would reach every
cluster. An online signer that issues intermediates, such as a fleet
OpenBao PKI mount, is a later option. It would be a value under a
`pki.ca.signer.driver` enum and is out of scope here.

## Verification before implementation

- On a live cluster, confirm that cert-manager's CA issuer sets `ca.crt`
  to the intermediate when the issuer chain excludes the root, and that
  issued `tls.crt` carries the leaf and the intermediate.
- Confirm that trust-manager accepts a root-only source Secret, and that
  Envoy verifies a `BackendTLSPolicy` backend against `cluster-ca`
  holding only the root.
- Confirm that CoreDNS etcd peers and clients accept an intermediate as
  their trust anchor.
- With two local contexts under one root, confirm a `pdns-remote` writer
  reaches the serving cluster with an empty `pki.trusted_cas`, and that
  each cluster's CoreDNS etcd rejects the other cluster's `etcd-client`
  certificate.
