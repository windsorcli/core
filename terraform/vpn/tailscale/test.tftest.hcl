mock_provider "tailscale" {}

variables {
  context_path  = "testdata"
  client_id     = "test"
  client_secret = "test"
}

# Verifies the minimal configuration: the context's policy file, MagicDNS on, and no split DNS.
run "minimal_configuration" {
  command = plan

  assert {
    condition     = tailscale_acl.this.acl == file("testdata/tailnet-policy.hujson")
    error_message = "The policy must be the context's tailnet-policy.hujson, unchanged."
  }

  assert {
    condition     = tailscale_acl.this.overwrite_existing_content == null && tailscale_acl.this.reset_acl_on_destroy == null
    error_message = "The module must not overwrite a policy it has not imported, or reset it on destroy."
  }

  assert {
    condition     = tailscale_dns_preferences.this.magic_dns
    error_message = "MagicDNS must be on by default."
  }

  assert {
    condition     = length(tailscale_dns_split_nameservers.this) == 0
    error_message = "No domain must have split DNS by default."
  }
}

# Verifies every optional input.
run "full_configuration" {
  command = plan

  variables {
    magic_dns         = false
    split_nameservers = { "example.test" = ["10.0.0.53"] }
  }

  assert {
    condition     = !tailscale_dns_preferences.this.magic_dns
    error_message = "magic_dns must turn MagicDNS off."
  }

  assert {
    condition     = tailscale_dns_split_nameservers.this["example.test"].nameservers == toset(["10.0.0.53"])
    error_message = "The domain must use its nameservers."
  }
}

# Verifies that empty credentials fail validation.
run "rejects_empty_credentials" {
  command = plan

  variables {
    client_id     = ""
    client_secret = ""
  }

  expect_failures = [var.client_id, var.client_secret]
}
