# Exported config blocks

Core lists these config blocks under `exports:` in `contexts/_template/blueprint.yaml`. Other blueprints, such as the manager, MAY read them. Each block's keys and types are part of core's public interface. Changing a key or type requires a coordinated change in consumers.

## gateway_endpoints

| Key | Type | Meaning |
|---|---|---|
| `internal_ip` | string | Internal gateway address, empty when unset |
| `external_ip` | string | External gateway address, empty when unset |
| `internal_mode` | string | `nodeport` or `loadbalancer` |
| `external_mode` | string | `nodeport`, `clusterip` or `loadbalancer` |
| `internal` | bool | An internal gateway exists |
| `internal_enabled` | bool | Internal gateway is on |
| `external_enabled` | bool | External gateway is on |
| `external_https` | bool | External gateway serves HTTPS |
| `internal_https` | bool | Internal gateway serves HTTPS |
| `cilium_lb` | bool | Cilium assigns the pool addresses |
| `public` | object | Route target for browser- and remote-facing services |
| `public.name` | string | `external`, `internal`, or empty when no gateway serves |
| `public.domain` | string | Domain for public routes |
| `public.ip` | string | Address of the public route target, empty when unset |
| `private` | object | Route target for operator-only services |
| `private.name` | string | `internal`, or empty when no internal gateway exists |
| `private.domain` | string | Domain for private routes, empty when no internal gateway exists |
| `private.ip` | string | Address of the private route target, empty when unset |
| `listener_hostports` | list of strings | Docker-desktop host port mappings, `port:port/tcp` entries |
| `external_listener_ports` | string | One-line JSON array of Service ports for the external gateway's `node_ports` |
| `internal_listener_ports` | string | One-line JSON array of Service ports for the internal gateway's `node_ports` |

## identity_provider

| Key | Type | Meaning |
|---|---|---|
| `realm` | string | Keycloak realm name |
| `display_name` | string | Label shown for the SSO provider |
| `admin_group` | string | Group granted cluster admin |
| `issuer` | string | OIDC issuer URL for external consumers |
| `backchannel_issuer` | string | OIDC issuer URL for in-cluster calls |

Admin credentials are not exported.

## load_balancer

| Key | Type | Meaning |
|---|---|---|
| `driver` | string | Load balancer driver, such as `cilium` or `kube-vip` |
| `mode` | string | `loadbalancer` or `nodeport` |
| `enabled` | bool | A load balancer is in use |
| `controller_required` | bool | A cloud or in-cluster controller must assign addresses |

## cluster_node_counts

| Key | Type | Meaning |
|---|---|---|
| `controlplanes` | number | Control plane node count, at least 1 |
| `workers` | number | Worker node count |

## storage_effective

| Key | Type | Meaning |
|---|---|---|
| `driver` | string | CSI driver for Talos clusters: `openebs`, `longhorn` or `mayastor`, and `hcloud` by default on Hetzner |
| `local_base_path` | string | Base path for directory-based volumes on Talos nodes |
| `quota` | bool | XFS project quotas apply to openebs volumes on Talos |
| `single_storage_type` | string | Disk type of the StorageClass on EKS, AKS and GKE, absent when unset |

EKS and AKS use the cloud CSI driver. On those clusters `driver` still resolves to `openebs`, and consumers MUST NOT read it as the installed driver.

## storage_classes

| Key | Type | Meaning |
|---|---|---|
| `names` | list of strings | StorageClasses core creates, out of `single`, `replicated` and `local`. Empty when core deploys no CSI driver |
| `default` | string | StorageClass with the default annotation, empty when `names` is empty |
| `replicated` | bool | `names` includes `replicated` |
| `app_data` | string | StorageClass for data the app does not replicate itself. `replicated` on `topology: ha` with a `replicated` class, otherwise empty |

An empty `app_data` means the claim omits `storageClassName` and takes the default class.

`replicated` keeps three copies on three different nodes. On a cluster with fewer storage nodes, set the layer's `storage_class` to `single`.

## talos_node_images

Core defines this block only on clusters with `cluster.driver: talos`.

| Key | Type | Meaning |
|---|---|---|
| `preload` | list of strings | References of the images that a node needs before a registry in the cluster has content, sorted. The same on every platform for one Talos version, network driver and `cluster.registry.enabled` setting |

`preload` has the Kubernetes images of the Talos version, `kubelet-csr-approver`, and the images of the network driver. With `cluster.registry.enabled`, it also has the registry image.

## cluster_architectures

A list of strings with no keys: the CPU types that the nodes of the cluster have or can get, `amd64` and `arm64`, sorted. It is never empty. It resolves from `values.yaml` alone, with no Terraform output. Core defines it on every platform but `none`.

The Windsor CLI reads this block by name when `windsor bundle --air-gap` selects images.

On Talos, it has the type of each node, and of the nodes that a pool has above its `nodes` entries. The machine image that core selects decides the type of a VM, and `arch` on a node or pool does not change it. That image is `amd64` on AWS, vSphere, Hyper-V, Nutanix and remote Incus, `proxmox.arch` on Proxmox, and `workstation.arch` on a local workstation. On Hetzner, a server is `arm64` when its `instance_type` starts with `cax`. `arch` counts on bare-metal nodes, on Nutanix with `nutanix.image_url`, and on Incus with `image` on the pool. On EKS, AKS and GKE, it has `amd64` for the system nodes and the type of each pool in `cluster.pools`. On EKS, a pool named `system` replaces the system nodes, so the list can be `arm64` alone. A pool with `count: 0` counts when it autoscales.
