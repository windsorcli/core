# Changelog

Breaking config changes worth a manual look before upgrading. Release notes
for everything else are generated from merged PRs.

## Unreleased

### Copy the Quickwit metastore to its volume before you upgrade

This applies to contexts with `observability.logs_driver: quickwit`. The
metastore kept its files on the pod's temporary disk, so the upgrade starts
a metastore that cannot find earlier logs. Copy the files to the
`quickwit-indexes` volume first:

```sh
kubectl -n system-observability exec deploy/quickwit-metastore -- tar -C /quickwit/qwdata/indexes -cf - . |
  kubectl -n system-observability exec -i quickwit-indexer-0 -- tar -C /quickwit/qwdata/indexes -xf -
```

Upgrade immediately after the copy. Search cannot find logs that Quickwit
indexes between the copy and the metastore restart.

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
