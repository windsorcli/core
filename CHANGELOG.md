# Changelog

Breaking config changes worth a manual look before upgrading. Release notes
for everything else are generated from merged PRs.

## Unreleased

### The static demo app is removed

This applies to contexts that set `demo.resources.static: true`. The upgrade
deletes the `demo-static` namespace, including the `content` volume and its
data. To keep the files, copy them before you upgrade:

```sh
windsor exec -- kubectl -n demo-static exec deploy/website -- tar -C /usr/src/app -cf - . > demo-static.tar
```

Then remove `demo.resources.static` from `values.yaml`, even if it is `false`.
While the key is there, `windsor init`, `up`, `bootstrap`, and `configure` stop
with a schema error. `windsor apply` and `upgrade` only warn.

### Charts come from the `*` entry in `registries`

This applies to contexts that set an `endpoint` in the `*` entry of
`registries` and leave `charts.registry` unset. Flux now pulls every Helm chart
from that endpoint, with the `username` and `password` of the entry. Before,
the charts came from their vendors. Fill the registry before you upgrade:

```sh
windsor show artifacts --charts-to harbor.example.com/windsor -o flux-mirror | flux mirror sync -
```

If the registry holds only images, or is a pull-through cache, keep the charts
at their vendors:

```yaml
charts:
  registry: ""
```

With a private chart registry, the Kyverno policy `require-chart-registry`
rejects each `HelmRepository` and chart `OCIRepository` that has a URL outside
that registry, including the ones you add yourself.

Terraform still installs the Flux charts from their vendors when the `*` entry
has a login, when `pki.trusted_cas` is set, or when the endpoint uses `http://`.

### A Job in the cluster installs Cilium

Terraform no longer runs Helm for `cni/cilium`. It creates the Job
`kube-system/cilium-install`, which runs Helm in the cluster. On a cluster that
runs Cilium already, the first `windsor apply` takes the Helm release out of the
Terraform state and creates the Job, which changes nothing.

- With `charts.registry` or a `*` entry in `registries`, the Job always reads
  the chart from that registry, also over `http://`, with a login, or with a CA
  from `pki.trusted_cas`. The registry MUST hold the `cilium` chart before you
  create a cluster.
- `windsor destroy terraform cni` no longer uninstalls Cilium. A full
  `windsor destroy` still does, because Flux uninstalls the release.

### Chart sources are in `system-gitops`

This applies to patches, alerts, and scripts that select an `OCIRepository` of a
Helm chart by namespace. Every chart `OCIRepository` of the blueprint is now in
`system-gitops`. Before, each one was in the namespace of its `HelmRelease`, such
as `system-dns`. Change the namespace in your patches and selectors.

A blueprint that uses core as a source keeps its own chart sources where they
are, unless the charts come from a private registry with a login or a private
CA. Then move each `OCIRepository` to `system-gitops`, set `chartRef.namespace`
in its `HelmRelease`, and add these fields to the `OCIRepository`:

```yaml
serviceAccountName: ${chart_registry_service_account:=default}
certSecretRef:
  name: ${chart_registry_ca_secret:=''}
```

### Set the storage class of existing volumes on HA clusters

With `topology: ha` and a `replicated` StorageClass, an unset
`mqtt.storage_class` or `virtualization.vms.<name>.disk.storage_class` now
means `replicated`. A bound PersistentVolumeClaim cannot change class. Flux or
Helm fails to apply that layer and stops updating it, and the data stays on
the volume.

This affects a HA cluster on its first upgrade to this release, a context that
changes `topology` to `ha` or changes `storage.driver`, and volumes that
already use `single`. List the class of each claim before the change:

```sh
kubectl get pvc -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,CLASS:.spec.storageClassName
```

Then, for each layer that has volumes, do one of these:

1. Set the key to the class the volumes have now.
2. Back up the data, stop the app, delete the claim, apply with the new class
   and restore the data.

### Reboot Talos nodes that use a private registry CA

This applies to Talos contexts with `pki.trusted_cas` and an https
`registries` endpoint. Talos nodes now add those CAs to their system roots
with a `TrustedRootsConfig` document, which replaces the per-host
`RegistryTLSConfig` documents. A running containerd keeps the roots it
already loaded, so pulls from a privately signed mirror can fail with x509
errors until the node reboots. Reboot the nodes one at a time after you apply
the upgrade:

```sh
talosctl reboot --nodes <node-ip>
```

Reboot them again after any later change to `pki.trusted_cas`.

### Quickwit keeps its metastore on the index volume

This applies to contexts with `observability.logs_driver: quickwit`. The
metastore now stores its files on the `quickwit-indexes` volume instead of
the pod's temporary disk. An existing deployment loses the index definitions
the old metastore held, so search cannot find logs indexed before the upgrade.

The volume can also hold split files that no index lists, left by the
janitor and by earlier metastore restarts. Quickwit does not remove them.
To delete the unlisted files that are more than an hour old, run this after
the upgrade. The logs in those files are lost permanently.

```sh
kubectl -n system-observability exec quickwit-indexer-0 -- sh -c '
  cd /quickwit/qwdata/indexes
  for m in */metastore.json; do
    grep -q split_id "$m" || continue
    find "${m%/*}" -name "*.split" -mmin +60 | while read -r f; do
      id=$(basename "$f" .split)
      grep -q "\"$id\"" "$m" || rm -v "$f"
    done
  done'
```

### The cluster CA is always installed

Every context now runs the `pki/ca` Terraform step and installs
trust-manager, and the `private` ClusterIssuer always signs with the
cluster CA. `pki.enabled` is deprecated and ignored. Contexts that left it
unset or `false` outside dev mode used a selfsigned `private` issuer, so
cert-manager reissues their workload certificates on upgrade.

| Old | New |
| --- | --- |
| `pki.private_ca.cert` | `pki.ca.cert` |
| `pki.private_ca.key` | `pki.ca.key` |

`pki.private_ca` still works as a fallback when `pki.ca` is unset.

### `addons.*` flattened into top-level schema keys

The `addons` namespace is gone. Update `values.yaml`:

| Old | New |
| --- | --- |
| `addons.private_ca.enabled` | `pki.enabled` |
| `addons.private_dns.enabled` | `dns.private.enabled` |
| `addons.observability.*` | `observability.*` |
| `addons.object_store.*` | `object_store.*` |
| `addons.database.*` | `database.*` |

Any `addons:` key left in `values.yaml` now fails schema validation at
`windsor apply`/`windsor test`.

### Hetzner rejects `dns.private_domain`

Hetzner has no private DNS and no internal gateway. A context with
`platform: hetzner` and `dns.private_domain` set now fails composition. Remove
`dns.private_domain` and use `dns.public_domain`. Dev mode is unaffected.
