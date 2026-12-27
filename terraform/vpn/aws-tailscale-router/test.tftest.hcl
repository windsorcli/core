mock_provider "aws" {
  mock_data "aws_iam_outbound_web_identity_federation" {
    defaults = {
      issuer_identifier = "https://example.tokens.sts.global.api.aws"
    }
  }
  mock_data "aws_ssm_parameter" {
    defaults = {
      value = "ami-0123456789abcdef0"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/tailscale-router-test"
    }
  }
}

mock_provider "tailscale" {
  mock_resource "tailscale_federated_identity" {
    defaults = {
      id       = "client-id-1"
      audience = "api.tailscale.com/client-id-1"
    }
  }
}

variables {
  context_id       = "test"
  vpc_id           = "vpc-12345678"
  subnet_ids       = ["subnet-1"]
  advertise_routes = ["10.0.0.0/16"]
  hostname_prefix  = "prod"
  client_id        = "oauth-client"
  # checkov:skip=CKV_SECRET_6: test placeholder
  client_secret = "oauth-secret"
}

run "single_router" {
  command = apply

  assert {
    condition     = length(aws_instance.this) == 1
    error_message = "One subnet should give one router"
  }

  assert {
    condition     = aws_instance.this[0].associate_public_ip_address == false && aws_instance.this[0].metadata_options[0].http_tokens == "required"
    error_message = "The router should have no public IP and require IMDSv2"
  }

  assert {
    condition     = length(aws_security_group.this.ingress) == 0
    error_message = "The router security group should admit no inbound traffic"
  }

  assert {
    condition     = tailscale_federated_identity.this.subject == aws_iam_role.this.arn && tailscale_federated_identity.this.issuer == "https://example.tokens.sts.global.api.aws"
    error_message = "The federated identity should trust the router role from the account issuer"
  }

  assert {
    condition     = toset(tailscale_federated_identity.this.scopes) == toset(["auth_keys"]) && toset(tailscale_federated_identity.this.tags) == toset(["tag:router"])
    error_message = "The federated identity should hold only the auth_keys scope and the router tag"
  }

  assert {
    # checkov:skip=CKV_SECRET_6: test placeholder
    condition     = jsondecode(aws_iam_role_policy.this.policy).Statement[0].Condition["ForAnyValue:StringEquals"]["sts:IdentityTokenAudience"] == "api.tailscale.com/client-id-1"
    error_message = "The role policy should limit the token to the audience of the identity"
  }

  assert {
    condition = alltrue([
      strcontains(aws_instance.this[0].user_data, "--client-id='client-id-1?ephemeral=false&preauthorized=true'"),
      strcontains(aws_instance.this[0].user_data, "--advertise-routes='10.0.0.0/16'"),
      strcontains(aws_instance.this[0].user_data, "--advertise-tags='tag:router'"),
      strcontains(aws_instance.this[0].user_data, "--hostname=\"prod-router-$instance_id\""),
      !strcontains(aws_instance.this[0].user_data, "oauth-secret"),
    ])
    error_message = "User data should join with the federated identity and hold no secret"
  }

  assert {
    condition     = data.tailscale_device.this[0].hostname == "prod-router-${aws_instance.this[0].id}" && data.tailscale_device.this[0].wait_for == "10m"
    error_message = "The apply should wait for the router device"
  }
}

run "router_per_subnet" {
  command = plan

  variables {
    subnet_ids       = ["subnet-1", "subnet-2"]
    advertise_routes = ["10.0.0.0/16", "10.9.0.2/32"]
  }

  assert {
    condition     = [for router in aws_instance.this : router.subnet_id] == ["subnet-1", "subnet-2"]
    error_message = "Each subnet should get one router"
  }
}

run "destroy_does_not_wait" {
  command = plan

  variables {
    operation = "destroy"
  }

  assert {
    condition     = length(data.tailscale_device.this) == 0
    error_message = "A destroy should not wait for devices"
  }
}

run "rejects_invalid_inputs" {
  command = plan

  variables {
    subnet_ids       = []
    advertise_routes = ["10.0.0.0"]
    hostname_prefix  = "Prod_"
    tags             = ["router"]
  }

  expect_failures = [var.subnet_ids, var.advertise_routes, var.hostname_prefix, var.tags]
}
