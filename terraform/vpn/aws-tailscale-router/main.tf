# The vpn/aws-tailscale-router module launches Tailscale subnet routers in private subnets of an AWS
# VPC. Each router joins the tailnet with its IAM role through workload identity federation.

# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
    tailscale = {
      source  = "tailscale/tailscale"
      version = "0.30.0"
    }
  }
}

provider "aws" {
  region = var.region
}

# The provider works on the tailnet that owns the OAuth client.
provider "tailscale" {
  oauth_client_id     = var.client_id
  oauth_client_secret = var.client_secret
}

# =============================================================================
# Identity
# =============================================================================

locals {
  name = "tailscale-router-${var.context_id}"
  tags = var.context_id != "" ? { "windsorcli.dev/context-id" = var.context_id } : {}
}

# The outbound identity federation of the account. It MUST be enabled before the first apply.
data "aws_iam_outbound_web_identity_federation" "this" {}

# The IAM role is the identity of the router instances.
resource "aws_iam_role" "this" {
  name = local.name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

# The federated identity lets the IAM role create auth keys that carry the router tags.
resource "tailscale_federated_identity" "this" {
  description = substr(local.name, 0, 50)
  issuer      = data.aws_iam_outbound_web_identity_federation.this.issuer_identifier
  subject     = aws_iam_role.this.arn
  scopes      = ["auth_keys"]
  tags        = var.tags
}

# The role policy allows a short-lived token for the audience of the federated identity only.
resource "aws_iam_role_policy" "this" {
  name = local.name
  role = aws_iam_role.this.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sts:GetWebIdentityToken"
      Resource = "*"
      Condition = {
        "ForAnyValue:StringEquals" = { "sts:IdentityTokenAudience" = tailscale_federated_identity.this.audience }
        NumericLessThanEquals      = { "sts:DurationSeconds" = "300" }
      }
    }]
  })
}

# The instance profile attaches the role to the router instances.
resource "aws_iam_instance_profile" "this" {
  name = local.name
  role = aws_iam_role.this.name
  tags = local.tags
}

# =============================================================================
# Router Instances
# =============================================================================

locals {
  user_data = <<-EOT
    #!/bin/bash
    set -euo pipefail
    printf 'net.ipv4.ip_forward = 1\nnet.ipv6.conf.all.forwarding = 1\n' > /etc/sysctl.d/99-tailscale.conf
    sysctl -p /etc/sysctl.d/99-tailscale.conf
    curl -fsSL --retry 5 https://pkgs.tailscale.com/stable/amazon-linux/2023/tailscale.repo -o /etc/yum.repos.d/tailscale.repo
    dnf install -y tailscale
    systemctl enable --now tailscaled
    token=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)
    instance_id=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/instance-id)
    for attempt in $(seq 1 30); do
      tailscale up \
        --client-id='${tailscale_federated_identity.this.id}?ephemeral=false&preauthorized=true' \
        --audience='${tailscale_federated_identity.this.audience}' \
        --advertise-tags='${join(",", var.tags)}' \
        --advertise-routes='${join(",", var.advertise_routes)}' \
        --hostname="${var.hostname_prefix}-router-$instance_id" && exit 0
      sleep 10
    done
    exit 1
  EOT
}

# The latest Amazon Linux 2023 arm64 AMI.
data "aws_ssm_parameter" "ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

# The router security group admits no inbound traffic. Other groups reference it to admit the routers.
resource "aws_security_group" "this" {
  # checkov:skip=CKV2_AWS_5: Attached to the router instances.
  name        = local.name
  description = "Tailscale subnet routers"
  vpc_id      = var.vpc_id

  egress {
    # checkov:skip=CKV_AWS_382: A subnet router forwards to any port of the advertised routes.
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "All outbound traffic"
  }

  tags = merge(local.tags, { Name = local.name })
}

# The router instances, one in each subnet. All of them advertise the same routes.
resource "aws_instance" "this" {
  # checkov:skip=CKV_AWS_126: Detailed monitoring is billed per instance.
  count                       = length(var.subnet_ids)
  ami                         = data.aws_ssm_parameter.ami.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[count.index]
  vpc_security_group_ids      = [aws_security_group.this.id]
  iam_instance_profile        = aws_iam_instance_profile.this.name
  associate_public_ip_address = false
  ebs_optimized               = true
  user_data                   = local.user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    encrypted   = true
  }

  tags        = merge(local.tags, { Name = "${local.name}-${count.index}" })
  volume_tags = merge(local.tags, { Name = "${local.name}-${count.index}" })

  depends_on = [aws_iam_role_policy.this]

  lifecycle {
    create_before_destroy = true
    ignore_changes        = [ami]
  }
}

# Holds the apply until each router has joined the tailnet.
data "tailscale_device" "this" {
  count    = var.operation == "destroy" ? 0 : length(var.subnet_ids)
  hostname = "${var.hostname_prefix}-router-${aws_instance.this[count.index].id}"
  wait_for = "10m"
}
