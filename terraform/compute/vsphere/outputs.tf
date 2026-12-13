# -----------------------------------------------------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------------------------------------------------

output "network_name" {
  description = "Port group name the VMs are attached to"
  value       = var.network
}

output "instances" {
  description = "Flat list of all VMs. Generic shape (name, hostname, ipv4, ipv6, status, type, image, role) matching compute/hyperv and compute/incus"
  value       = local.instances_output
}

output "controlplanes" {
  description = "Controlplane VMs formatted for cluster/talos (hostname, endpoint, node). Populated once vmtoolsd reports a guest IP to vCenter"
  value       = local.controlplanes_output
}

output "workers" {
  description = "Worker VMs formatted for cluster/talos (hostname, endpoint, node). Populated once vmtoolsd reports a guest IP to vCenter"
  value       = local.workers_output
}

output "machine_secrets" {
  description = "Talos cluster identity. Pass to cluster/talos as var.machine_secrets so it shares the same cluster CA."
  value       = length(talos_machine_secrets.this) > 0 ? talos_machine_secrets.this[0].machine_secrets : null
  sensitive   = true
}

output "client_configuration" {
  description = "Talos client configuration (CA cert + admin cert/key). Pass to cluster/talos as var.client_configuration."
  value       = length(talos_machine_secrets.this) > 0 ? talos_machine_secrets.this[0].client_configuration : null
  sensitive   = true
}

output "machine_configurations" {
  description = "Rendered Talos machineconfig per cluster node name, as baked into guestinfo. Empty when cluster_endpoint is empty."
  value       = merge({ for k, v in data.talos_machine_configuration.controlplane : k => v.machine_configuration }, { for k, v in data.talos_machine_configuration.worker : k => v.machine_configuration })
  sensitive   = true
}
