---
title: Demo add-on
description: Sample applications (PostgreSQL cluster, Istio bookinfo) for blueprint validation.
---

# Demo

Two independent sample workloads, each gated by its own
`demo.resources.<name>` flag. The add-on itself is gated by
`demo.enabled == true`. With it on, `database` defaults to `true` and
`bookinfo` to `false`.

The two options aren't related to each other beyond living in sibling
`demo-*` namespaces. `database` creates a `Cluster` CR (CloudNativePG
driver) for `database.postgres.enabled`, and a cloud database such as an RDS
`Instance` CR (the `kustomize/database` worked example) for
`database.postgres.cloud.enabled`. `bookinfo` exercises a non-trivial
multi-service upstream manifest with Pod Security Admission constraints.

`demo-bookinfo` runs at PSA `restricted` to validate that the cluster's
policies admit security-conscious workloads. `demo-database` runs at
`baseline`.

## Architecture

```mermaid
flowchart LR
  flux[Flux helm-controller]

  subgraph demobook[demo-bookinfo]
    book_route[HTTPRoute<br/>bookinfo.EXTERNAL_DOMAIN]
    book_svcs[productpage / details<br/>reviews / ratings]
  end

  subgraph demodb[demo-database]
    demo_cluster["Cluster demo-cluster<br/>(driver: cloudnativepg)"]
    demo_instance["Instance demo-db<br/>(driver: rds)"]
  end

  cnpg[(CloudNativePG operator<br/>from database add-on)]
  crossplane[(provider-aws-rds<br/>from provisioning add-on)]
  gateway[Cluster Gateway]

  flux ==> book_svcs & demo_cluster & demo_instance
  cnpg -.reconciles.-> demo_cluster
  crossplane -.reconciles.-> demo_instance
  gateway --> book_route --> book_svcs
```

The two sub-stacks are independent, so disabling one doesn't affect
the other. `database` is the only one with a cross-add-on dependency:
`database` (CloudNativePG) with `database.postgres.enabled`, `provisioning`
(Crossplane) with `database.postgres.cloud.enabled`, or both when both are on.

## Recipes

### Both demos

```yaml
- name: demo
  path: demo
  dependsOn: [database]
  components: [database, database/cloudnativepg, bookinfo]
```

Set `demo.resources.{database,bookinfo}: true` and
`database.postgres.enabled: true` in `values.yaml`, and the facet expands to
the above. Dev contexts enable `database.postgres` by default.

### Postgres Cluster CR only (driver: cloudnativepg)

```yaml
- name: demo
  path: demo
  dependsOn: [database]
  components: [database, database/cloudnativepg]
```

Requires the `database` add-on. The Cluster CR creates 2 postgres
instances against the default StorageClass.

### RDS Instance CR only (driver: rds)

```yaml
- name: demo
  path: demo
  dependsOn: [provisioning]
  components: [database, database/rds]
  substitutions:
    cluster_name: cluster-<context-id>
```

Requires the `provisioning` add-on (`database.postgres.cloud.enabled: true`,
with the `rds` driver, the AWS default). The Instance CR creates one `db.t4g.micro` Postgres instance
against the `<cluster-name>-crossplane-rds` DB subnet group Terraform
provisions.


## Substitutions

| Name | Required when | Effect |
|---|---|---|
| `bookinfo_gateway` | `demo.resources.bookinfo: true` AND `gateway.enabled: true` | Gateway the bookinfo HTTPRoute attaches to: `internal`, or `external` when no internal gateway exists. |
| `bookinfo_domain` | `demo.resources.bookinfo: true` AND `gateway.enabled: true` | Hostname suffix for the bookinfo HTTPRoute (`bookinfo.${bookinfo_domain}`). `dns.private_domain` for `internal`, `dns.public_domain` for `external`. |
| `demo_database_name` | `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` | Fixed value `demo`, from the facet's own `demo_database_name` config. Sets RDS's `dbName` directly, and names the database the demo `AppRole` owns. Passed by the facet itself. |
| `cloudsql_region` | `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` AND `database.postgres.cloud.driver == 'cloudsql'` | From `terraform_output('network', 'region')`. Sets the `demo-db` DatabaseInstance's `region`. Passed by the facet itself. |

## Components

### `database`

_Enabled when `demo.resources.database: true`._

Creates the `demo-database` namespace. Always paired with a driver variant below.

### `database/credentials`

_Enabled when `demo.resources.database: true` AND `database.postgres.cloud.enabled: true`._

A `demo-app` `AppRole` in `demo-database`, naming `demo-db` and the `demo` database. Requires `kustomize/provisioning`'s `crossplane/app-role` Composition. Driver-agnostic: the same component serves rds, azuredb, and cloudsql. The monitoring role is provisioned automatically instead, by `kustomize/provisioning`'s own `crossplane/postgres-monitor` `WatchOperation`.

### `database/cloudnativepg`

_Enabled when `demo.resources.database: true` AND `database.postgres.enabled == true`._

A `Cluster` CR `demo-cluster` (2 instances, 100 max_connections, 1Gi PVC, PodMonitor enabled). Requires the `database` add-on so the CloudNativePG operator can reconcile the CR.

### `database/rds`

_Enabled when `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` AND `database.postgres.cloud.driver == 'rds'`._

An `rds.aws.upbound.io/v1beta3` `Instance` CR `demo-db` (db.t4g.micro, 20Gi, Crossplane-generated admin password) — just the database definition, no provider wiring. `dbSubnetGroupName`, `vpcSecurityGroupIds`, and `kmsKeyId` all come from `kustomize/database`'s own Kyverno defaulting policy, same as any third-party chart gets them. `kustomize/provisioning`'s `crossplane/aws-rds` component's `WatchOperation` reacts to this CR directly, provisioning the connection config and monitoring role without this facet's involvement.

### `database/azuredb`

_Enabled when `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` AND `database.postgres.cloud.driver == 'azuredb'`._

A `dbforpostgresql.azure.upbound.io/v1beta1` `FlexibleServer` CR `demo-db` (B_Standard_B1ms, 32Gi, Crossplane-generated admin password, no public access) plus a `FlexibleServerDatabase` CR `demo` — just the database definition, no provider wiring. `resourceGroupName`, `delegatedSubnetId`, `privateDnsZoneId`, and any customer-managed key all come from `kustomize/database`'s own Kyverno defaulting policies, same as any third-party chart gets them. `kustomize/provisioning`'s `crossplane/azure-postgres` component's `WatchOperation` reacts to this CR directly, provisioning the connection config and monitoring role without this facet's involvement.

### `database/cloudsql`

_Enabled when `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` AND `database.postgres.cloud.driver == 'cloudsql'`._

A `sql.gcp.upbound.io/v1beta2` `DatabaseInstance` CR `demo-db` (db-f1-micro, private IP only, create-only: no in-place updates) plus a `Database` CR `demo` — just the database definition, no provider wiring. `privateNetwork` and any customer-managed key both come from `kustomize/database`'s own Kyverno defaulting policies, same as any third-party chart gets them. `kustomize/provisioning`'s `crossplane/gcp-cloudsql` component's `WatchOperation` reacts to this CR directly, generating the admin password, applying it onto the instance's own admin `User`, and provisioning the connection config and monitoring role without this facet's involvement.

### `bookinfo`

_Enabled when `demo.resources.bookinfo: true`._

Pulls the upstream Istio bookinfo sample at tag `1.22.8` into `demo-bookinfo` (PSA `restricted`) and applies SecurityContext patches to the four Deployments (productpage, details, ratings, reviews) so the upstream manifests satisfy the namespace's PSA.

### `bookinfo/gateway`

_Enabled when `demo.resources.bookinfo: true` AND `gateway.enabled: true`._

HTTPRoute exposing productpage at `bookinfo.${bookinfo_domain}`. It attaches to the internal gateway, or to the external gateway when no internal one exists (Hetzner). Skipped on clusters without Gateway API.

## Dependencies

| Add-on | Required when | Reason |
|---|---|---|
| `database` | `demo.resources.database: true` AND `database.postgres.enabled == true` | The CloudNativePG operator must be reconciling before the `demo-cluster` Cluster CR can come up. Wired as a conditional `dependsOn` in the facet. |
| `provisioning` | `demo.resources.database: true` AND `database.postgres.cloud.enabled: true` | Crossplane's provider must finish installing before the `demo-db` CR's CRD is registered. Wired as a conditional `dependsOn` in the facet. |
| `gateway-resources` | `bookinfo/gateway` is enabled | The HTTPRoute needs the cluster Gateway to be Programmed first. Wired as a conditional `dependsOn` in the facet. |


## See also

- [contexts/_template/facets/option-demo.yaml](../../contexts/_template/facets/option-demo.yaml) for the canonical wiring.
- Related add-ons: [database](../database/) (CloudNativePG operator) and [provisioning](../provisioning/) (Crossplane, `database.postgres.cloud`) for the Postgres demo, [gateway](../gateway/) (route handling).
