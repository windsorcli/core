---
title: Terraform module reference
description: Reference index for the Terraform modules in this blueprint.
---

# terraform/

Reference index for the Terraform modules in this blueprint. The
**Infrastructure** narrative on the docs site explains what this layer
does, when to pick which driver, and how it relates to the Cluster
layer. Links from there land here.

## Modules

<!-- BEGIN_INDEX -->

| Path | Purpose |
|---|---|
| [backend](backend/) | Remote Terraform state (S3, AzureRM, GCS, Kubernetes). |
| [backend/azurerm](backend/azurerm/) | Remote Terraform state on Azure Blob + native lease. |
| [backend/gcs](backend/gcs/) | Remote Terraform state on Google Cloud Storage. |
| [backend/kubernetes](backend/kubernetes/) | Namespace for Terraform state on the Kubernetes backend. |
| [backend/s3](backend/s3/) | Remote Terraform state on S3 + DynamoDB lock. |
| [backup-bucket](backup-bucket/) | Off-cluster object storage buckets for backups, with a credential scoped to each bucket. |
| [backup-bucket/aws](backup-bucket/aws/) | S3 bucket with an expiry rule and an IAM user scoped to the bucket. |
| [backup-bucket/backblaze](backup-bucket/backblaze/) | B2 bucket with an expiry rule and an application key scoped to the bucket. |
| [backup-bucket/cloudflare](backup-bucket/cloudflare/) | R2 bucket with an expiry rule and an account token scoped to the bucket. |
| [cluster](cluster/) | Kubernetes control plane provisioning across Talos, EKS, and AKS. |
| [cluster/aws-eks](cluster/aws-eks/) | Managed Kubernetes control plane on AWS. |
| [cluster/aws-eks/additions](cluster/aws-eks/additions/) | system-dns namespace and external-dns ConfigMap for EKS. |
| [cluster/azure-aks](cluster/azure-aks/) | Managed Kubernetes control plane on Azure. |
| [cluster/gcp-gke](cluster/gcp-gke/) | Managed Kubernetes control plane on GCP. |
| [cluster/talos](cluster/talos/) | Self-hosted Kubernetes control plane via the Talos API. |
| [cluster/talos/extensions](cluster/talos/extensions/) | Talos image build with system extensions. |
| [cni](cni/) | Out-of-band Cilium bootstrap for Talos clusters before Flux. |
| [cni/cilium](cni/cilium/) | Out-of-band Cilium bootstrap for Talos clusters. |
| [compute](compute/) | Talos compute substrate across Docker, Hyper-V, Incus, and Proxmox VE. |
| [compute/aws-ec2](compute/aws-ec2/) | Launches Talos Linux nodes on EC2 for the aws platform when the cluster driver is talos. |
| [compute/docker](compute/docker/) | Talos containers on Docker. |
| [compute/hcloud](compute/hcloud/) | Provisions Talos Linux nodes on Hetzner Cloud. |
| [compute/hyperv](compute/hyperv/) | Talos VMs on Hyper-V (Windows host). |
| [compute/incus](compute/incus/) | Talos VMs on Incus. |
| [compute/proxmox](compute/proxmox/) | Talos VMs on Proxmox VE. |
| [compute/vsphere](compute/vsphere/) | Talos VMs on VMware vSphere. |
| [database](database/) | Cloud-managed database infrastructure for application-requested Postgres. |
| [database/aws-rds](database/aws-rds/) | KMS encryption key for RDS storage, shared across every database in a context. |
| [database/azure-postgres](database/azure-postgres/) | Resource group, private DNS zone, NSG, and optional customer-managed key for Azure Database for PostgreSQL Flexible Server. |
| [database/gcp-cloudsql](database/gcp-cloudsql/) | Private service connection, KMS key, and admin credentials for Cloud SQL. |
| [dns](dns/) | Public DNS zones for ACME certificates and external-dns. |
| [dns/pdns-api-key](dns/pdns-api-key/) | Generated API key for the in-cluster PowerDNS server and its external-dns provider. |
| [dns/zone/azure-dns](dns/zone/azure-dns/) | DNS zone on Azure DNS. |
| [dns/zone/cloudflare](dns/zone/cloudflare/) | Looks up or creates a public Cloudflare zone. |
| [dns/zone/gcp-dns](dns/zone/gcp-dns/) | DNS zone on Google Cloud DNS. |
| [dns/zone/hetzner](dns/zone/hetzner/) | Creates a primary Hetzner DNS zone via the official hcloud provider. |
| [dns/zone/route53](dns/zone/route53/) | Public DNS zone on AWS Route53. |
| [gitops](gitops/) | Flux installation that hands reconciliation to the kustomize layer. |
| [gitops/flux](gitops/flux/) | Flux installation; hands reconciliation to the kustomize/ layer. |
| [host](host/) | Host-level objects that several contexts share and that outlive any one context. |
| [host/incus](host/incus/) | Shared ZFS storage pool on every member of one Incus cluster, kept on destroy. |
| [host/proxmox](host/proxmox/) | Opt-in image datastore for Proxmox VE, created by one context and kept on destroy. |
| [network](network/) | Cloud network fabric for managed Kubernetes clusters. |
| [network/aws-vpc](network/aws-vpc/) | VPC + public/private subnets + NAT for EKS. |
| [network/azure-vnet](network/azure-vnet/) | VNet + subnets for AKS. |
| [network/gcp-vpc](network/gcp-vpc/) | VPC, subnets, and firewall rules for GKE. |
| [pki](pki/) | Private certificate authority for in-cluster TLS and Talos apiserver OIDC trust. |
| [pki/ca](pki/ca/) | Root CA generation (or BYO passthrough) for the private-CA add-on and Talos apiserver OIDC trust. |
| [provisioning](provisioning/) | IAM and Pod Identity plumbing that lets Crossplane's cloud providers act on the account. |
| [provisioning/crossplane-identity/aws](provisioning/crossplane-identity/aws/) | IAM and Pod Identity for Crossplane's AWS provider pods. |
| [provisioning/crossplane-identity/azure](provisioning/crossplane-identity/azure/) | Workload Identity and RBAC for Crossplane's Azure provider pods. |
| [provisioning/crossplane-identity/gcp](provisioning/crossplane-identity/gcp/) | Workload Identity Federation for Crossplane's GCP provider pods. |
| [tunnel](tunnel/) | Tunnel credentials and routes that connect the external gateway to the internet. |
| [tunnel/cloudflare](tunnel/cloudflare/) | Cloudflare Tunnel, remote configuration, and wildcard DNS record for the external gateway. |
| [workstation](workstation/) | Local-host networking, registry, and DNS for developer clusters. |
| [workstation/docker](workstation/docker/) | Local-host Docker network + registry. |
| [workstation/incus](workstation/incus/) | Local-host Incus bridge + registry. |
<!-- END_INDEX -->
