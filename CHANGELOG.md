# Changelog

Breaking config changes worth a manual look before upgrading. Release notes
for everything else are generated from merged PRs.

## Unreleased

### The upgrade copies the Quickwit metastore to its volume

This applies to contexts with `observability.logs_driver: quickwit`. The
metastore kept its files on the pod's temporary disk. The
`quickwit-metastore-copy` Job copies them to the `quickwit-indexes` volume,
and Quickwit upgrades after the copy succeeds. Search cannot find logs that
Quickwit indexes between the copy and the metastore restart.

The Job's service account can exec into any pod in `system-observability`.
The minor release after this one removes the Job. Upgrade through this release
first, or search loses the logs indexed before the upgrade.

If the Job cannot succeed, this command starts the upgrade without the copy,
and search loses the earlier logs:

```sh
kubectl -n system-observability create configmap quickwit-metastore-copied --from-literal=values.yaml='{}'
```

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
