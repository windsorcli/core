# The vpn/tailscale module manages the settings that apply to every device on one tailnet: the
# policy file, read from tailnet-policy.hujson in the context folder, MagicDNS, and split DNS.

# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "0.30.0"
    }
  }
}

# The provider works on the tailnet that owns the OAuth client.
provider "tailscale" {
  oauth_client_id     = var.client_id
  oauth_client_secret = var.client_secret
  scopes              = ["policy_file", "dns"]
}

# =============================================================================
# Policy
# =============================================================================

# The policy file of the tailnet. This resource owns the whole file, so an apply removes edits made
# in the admin console. Destroying it removes it from state and leaves the live policy in place.
resource "tailscale_acl" "this" {
  acl = file("${var.context_path}/tailnet-policy.hujson")
}

# =============================================================================
# DNS
# =============================================================================

# The MagicDNS setting of the tailnet.
resource "tailscale_dns_preferences" "this" {
  magic_dns = var.magic_dns
}

# The split DNS nameservers of each domain. Global nameservers and search domains are unmanaged.
resource "tailscale_dns_split_nameservers" "this" {
  for_each = var.split_nameservers

  domain      = each.key
  nameservers = each.value
}
