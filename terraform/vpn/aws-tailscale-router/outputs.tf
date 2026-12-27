output "security_group_id" {
  description = "ID of the router security group."
  value       = aws_security_group.this.id
}

output "instance_ids" {
  description = "IDs of the router instances."
  value       = aws_instance.this[*].id
}

output "federated_identity_id" {
  description = "Client ID of the federated identity that the routers join with."
  value       = tailscale_federated_identity.this.id
}

output "device_names" {
  description = "Full tailnet names of the routers. Empty on destroy."
  value       = data.tailscale_device.this[*].name
}
