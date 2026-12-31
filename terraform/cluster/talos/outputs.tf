#-----------------------------------------------------------------------------------------------------------------------
# Outputs
#-----------------------------------------------------------------------------------------------------------------------

output "registry_password" {
  description = "Password of the windsor user, which can push to the registry on the control planes. Null without registry_enabled."
  value       = one(random_password.registry[*].result)
  sensitive   = true
}
