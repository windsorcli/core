---
title: Kustomize add-on reference
description: Reference index for the Kustomize add-ons in this blueprint.
---

# kustomize/

Reference index for the Kustomize add-ons in this blueprint. The
**Cluster** narrative on the docs site explains what this layer does,
which add-ons are required vs. opt-in, and how the schema fields drive
composition. Links from there land here.

## Add-ons

<!-- BEGIN_INDEX -->

| Path | Purpose |
|---|---|
| [cni](cni/) | Cilium as the cluster CNI, bootstrapped via Terraform and adopted by Flux. |
| [compute](compute/) | Node-lifecycle controllers for elastic clusters (EKS cluster-autoscaler). |
| [csi](csi/) | Persistent storage drivers and StorageClasses. AWS EBS, Azure Disk, GCP Persistent Disk, OpenEBS host-path, and Longhorn distributed. |
| [database](database/) | CloudNativePG operator for in-cluster PostgreSQL, plus the driver-specific resources (ProviderConfig, monitoring, app-role) for RDS, Azure Database for PostgreSQL, and Cloud SQL. |
| [demo](demo/) | Sample applications (PostgreSQL cluster, static website, Istio bookinfo) for blueprint validation. |
| [devices](devices/) | Node Feature Discovery labels for USB serial devices and Intel and NVIDIA GPUs, and device plugins that expose them and optical drives as extended resources. |
| [dns](dns/) | external-dns for hostname publication and (opt-in) coredns or PowerDNS for in-cluster private DNS. |
| [gateway](gateway/) | Gateway API implementation (Envoy Gateway or Cilium) and the cluster's external and internal Gateways. |
| [identity](identity/) | Cluster identity provider (SSO) — hosted Keycloak or an external OIDC issuer. |
| [lb](lb/) | LoadBalancer Service implementation (AWS LB Controller, MetalLB, or kube-vip) for non-managed clusters. |
| [mqtt](mqtt/) | Mosquitto MQTT broker that issues credentials and ACLs from MQTTUser resources. |
| [object-store](object-store/) | SeaweedFS object store with an S3 API, one bucket and S3 identity for each consumer, and static clients for site buckets. |
| [observability](observability/) | Grafana dashboards and the cluster's log store (stdout, Quickwit, or Elasticsearch + Kibana). |
| [pki](pki/) | cert-manager, trust-manager, and the cluster's ClusterIssuers (selfsigned, private CA, ACME). |
| [policy](policy/) | Kyverno admission controller and the cluster's baseline policies. |
| [provisioning](provisioning/) | Crossplane, provider-aws-rds, provider-azure-dbforpostgresql, and provider-gcp-sql for application-requested cloud databases. |
| [security](security/) | Falco runtime threat detection that matches kernel events on every node against rules and logs each match as JSON. |
| [telemetry](telemetry/) | kube-prometheus-stack and FluentBit for cluster-level metrics and log collection. |
| [virtualization](virtualization/) | KubeVirt and the Containerized Data Importer, which run virtual machines on the cluster and import their disk images into volumes. |
| [vpn](vpn/) | Remote access VPN that lets devices outside the site reach private services by their private domain names. |
<!-- END_INDEX -->
