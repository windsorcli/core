# -----------------------------------------------------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------------------------------------------------

output "network_name" {
  description = "Port group name the VMs are attached to"
  value       = var.network
}

output "instances" {
  description = "Flat list of all VMs. Generic shape (name, hostname, ipv4, ipv6, status, type, image, role, instance_id) matching compute/hyperv and compute/incus"
  value       = local.instances_output
}

output "controlplanes" {
  description = "Controlplane VMs formatted for cluster/talos (hostname, endpoint, node, config_patches). Populated once vmtoolsd reports a guest IP to vCenter"
  value       = local.controlplanes_output
}

output "workers" {
  description = "Worker VMs formatted for cluster/talos (hostname, endpoint, node, config_patches). Populated once vmtoolsd reports a guest IP to vCenter"
  value       = local.workers_output
}

output "machine_secrets" {
  description = "Talos cluster identity. Pass to cluster/talos as var.machine_secrets so it shares the same cluster CA. Null when generate_machine_secrets is false."
  value       = length(talos_machine_secrets.this) > 0 ? talos_machine_secrets.this[0].machine_secrets : null
  sensitive   = true
}

output "client_configuration" {
  description = "Talos client configuration (CA cert + admin cert/key). Pass to cluster/talos as var.client_configuration."
  value       = length(talos_machine_secrets.this) > 0 ? talos_machine_secrets.this[0].client_configuration : null
  sensitive   = true
}
