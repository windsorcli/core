# -----------------------------------------------------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------------------------------------------------

output "network_name" {
  description = "Subnet the VMs are attached to"
  value       = var.subnet_name
}

output "instances" {
  description = "Flat list of all VMs. Generic shape (name, hostname, ipv4, ipv6, status, type, image, role, instance_id) matching compute/proxmox and compute/hyperv"
  value       = local.instances

  depends_on = [terraform_data.guest_addresses]
}

output "controlplanes" {
  description = "Controlplane VMs formatted for cluster/talos (hostname, endpoint, node, config_patches)"
  value       = local.controlplanes

  depends_on = [terraform_data.guest_addresses]
}

output "workers" {
  description = "Worker VMs formatted for cluster/talos (hostname, endpoint, node, config_patches)"
  value       = local.workers

  depends_on = [terraform_data.guest_addresses]
}
