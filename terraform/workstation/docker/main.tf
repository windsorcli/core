# The Docker Workstation module creates Windsor local-development containers using the Docker provider.
# It provisions a bridge network and containers for DNS, registries, and git livereload.
# Supports docker-desktop (published ports) and linux (Colima, native Linux, containerd) drivers. Does not create Talos controlplane containers.

# =============================================================================
# Provider Configuration
# =============================================================================

terraform {
  required_version = ">= 1.12.2"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "4.7.0"
    }
  }
}

# =============================================================================
# Locals
# =============================================================================

locals {
  domain_name = coalesce(var.domain_name, var.context)
  # Zones beyond domain_name that the Corefile also forwards to the cluster DNS.
  extra_domain_names = distinct([
    for d in [var.private_domain_name, var.public_domain_name] : d
    if d != null && d != "" && d != local.domain_name
  ])
  git_repo_name         = basename(var.project_root)
  compose_project       = "workstation-windsor-${var.context}"
  network_name_resolved = coalesce(var.network_name, "windsor-${var.context}")
  # Runtime: docker-desktop => localhost-only networking; colima/linux => advanced networking. Standardized with compute/docker.
  runtime                  = (var.runtime == "colima" || var.runtime == "docker") ? "linux" : var.runtime
  use_localhost_networking = local.runtime == "docker-desktop"
  publish_ports            = local.use_localhost_networking
  # Load balancer start IP: explicit or first host of next /24 from network_cidr
  loadbalancer_start_ip = coalesce(var.loadbalancer_start_ip, cidrhost(cidrsubnet(var.network_cidr, 8, 1), 1))
  # /24 containing loadbalancer_start_ip (for docker-desktop host 10)
  loadbalancer_cidr = "${join(".", concat(slice(split(".", local.loadbalancer_start_ip), 0, 3), ["0"]))}/24"
  # Webhook host: explicit, or primary node IP, or primary LB (localhost mode=host 10 in same /24, else loadbalancer_start_ip)
  webhook_host_derived = local.use_localhost_networking ? cidrhost(local.loadbalancer_cidr, 10) : local.loadbalancer_start_ip
  webhook_host         = coalesce(var.webhook_host, var.primary_node_ip, local.webhook_host_derived)
  webhook_url          = var.webhook_enabled ? "http://${local.webhook_host}:${var.webhook_port}/hook/${sha256("${var.webhook_token}${var.receiver_name}${var.receiver_namespace}")}" : null
  common_labels = [
    { label = "context", value = var.context },
    { label = "managed_by", value = "terraform" }
  ]
  # Registries: blueprint may pass null when workstation_registries is missing; treat as empty map.
  registries = coalesce(var.registries, {})
  # Fixed layout: 1=gateway, 2=dns, 3=git, node_start_offset=first node, 200..254=registries.
  gateway = cidrhost(var.network_cidr, 1)
  dns_ip  = cidrhost(var.network_cidr, 2)
  git_ip  = cidrhost(var.network_cidr, 3)
  # docker-desktop only: internal port the published host port 53 DNATs to.
  dns_host_answer_port = 5300
  registry_ip_base     = 200
  registry_ip_capacity = 255 - local.registry_ip_base
  registry_keys_sorted = sort(keys(local.registries))
  # Keep in sync with workstation/incus registry_hostname_base (same stripping logic).
  registry_remote_host = {
    for k, v in local.registries : k => try(
      split(":", split("/", trimprefix(trimprefix(v.remote, "https://"), "http://"))[0])[0],
      null
    )
  }
  registry_host_prefix = {
    for k, v in local.registries : k => (
      local.registry_remote_host[k] == k
      && length(split(".", k)) > 1
      ? join(".", slice(split(".", k), 0, length(split(".", k)) - 1))
      : k
    )
  }
  registry_ips = {
    for i, k in local.registry_keys_sorted : k => cidrhost(var.network_cidr, local.registry_ip_base + i)
  }
  service_ips = merge(
    { dns = local.dns_ip, git = local.git_ip },
    local.registry_ips
  )
  # Corefile forward: localhost mode = gateway:8053, else loadbalancer_start_ip
  dns_forward_target = coalesce(var.dns_forward_target, local.use_localhost_networking ? "${local.gateway}:8053" : local.loadbalancer_start_ip)

  # Docker Desktop nodes resolve public names through this zone.
  corefile_upstream = local.use_localhost_networking ? "/etc/resolv.conf" : "1.1.1.1 8.8.8.8"

  # Corefile hosts: only rendered in advanced-networking mode (CIDR-derived IPs); localhost
  # mode answers the whole zone via a wildcard template instead (see Corefile.tpl).
  corefile_host_entries = concat(
    var.enable_dns ? ["${local.dns_ip} dns.${local.domain_name}"] : [],
    [for k in local.registry_keys_sorted : "${local.registry_ips[k]} ${local.registry_host_prefix[k]}.${local.domain_name}"],
    var.enable_git ? ["${local.git_ip} git.${local.domain_name}"] : []
  )
  corefile_content = var.enable_dns ? templatefile("${path.module}/templates/Corefile.tpl", {
    context                  = local.domain_name
    host_entries             = local.corefile_host_entries
    dns_forward_target       = local.dns_forward_target
    use_localhost_networking = local.use_localhost_networking
    host_answer_port         = local.dns_host_answer_port
    extra_domain_names       = local.extra_domain_names
    upstream                 = local.corefile_upstream
  }) : ""
}

# =============================================================================
# Network
# =============================================================================

resource "docker_network" "main" {
  name       = local.network_name_resolved
  driver     = "bridge"
  attachable = false
  ingress    = false
  internal   = false
  ipv6       = false
  # Allow host (e.g. macOS via Colima VM) to reach container IPs directly; required when
  # host is not the Docker host. Same option used by docker-compose in local context.
  # Supported on Colima, Docker Desktop (Linux VM), and native Docker (Linux). Tradeoff:
  # containers are reachable at their bridge IPs from the host/LAN without port publishing.
  options = {
    "com.docker.network.bridge.gateway_mode_ipv4" = "nat-unprotected"
  }
  labels {
    label = "com.docker.compose.project"
    value = local.compose_project
  }
  ipam_config {
    subnet  = var.network_cidr
    gateway = local.gateway
  }
  # Provider drift: Docker returns computed/extra attrs (options, ipam_config, ipam_options) 
  # that differ from config and cause perpetual replace. ignore_changes is standard workaround 
  # (see kreuzwerker/docker#10). Trade-off: config changes to these blocks need recreation.
  lifecycle {
    ignore_changes = [
      ipam_options,
      options,
      ipam_config,
    ]
  }
}

# =============================================================================
# Images
# =============================================================================

resource "docker_image" "coredns" {
  count = var.enable_dns ? 1 : 0
  # artifact: type=image name=coredns/coredns
  name = "coredns/coredns:1.15.0@sha256:0a9d8c8ddf34347eb59aad9a8784f0710de88d6d112726d11d271f9bc6daca26"
}

resource "docker_image" "git_livereload" {
  count = var.enable_git ? 1 : 0
  # artifact: type=image name=ghcr.io/windsorcli/git-livereload
  name = "ghcr.io/windsorcli/git-livereload:v0.2.2@sha256:072a46e3f1f4067d7c899fe547e6041d6b8ce1acd3bd8f1ac520148020b6a428"
}

# =============================================================================
# Container: dns
# =============================================================================

resource "docker_container" "dns" {
  count   = var.enable_dns ? 1 : 0
  name    = "dns.${local.domain_name}"
  image   = docker_image.coredns[0].image_id
  command = ["-conf", "/etc/coredns/Corefile"]
  restart = "always"
  dynamic "labels" {
    for_each = local.common_labels
    content {
      label = labels.value.label
      value = labels.value.value
    }
  }
  labels {
    label = "role"
    value = "dns"
  }
  labels {
    label = "com.docker.compose.project"
    value = local.compose_project
  }
  dynamic "ports" {
    for_each = local.publish_ports ? [1] : []
    content {
      internal = local.dns_host_answer_port
      external = 53
      ip       = "127.0.0.1"
      protocol = "tcp"
    }
  }
  dynamic "ports" {
    for_each = local.publish_ports ? [1] : []
    content {
      internal = local.dns_host_answer_port
      external = 53
      ip       = "127.0.0.1"
      protocol = "udp"
    }
  }
  networks_advanced {
    name         = docker_network.main.name
    ipv4_address = local.dns_ip
    gw_priority  = 0
  }
  upload {
    content = local.corefile_content
    file    = "/etc/coredns/Corefile"
  }
  # Daemon-level log-opts (e.g. GitHub Actions runners) leak into state and force
  # replacement on re-plan when config omits them. Ignore to keep plans stable.
  lifecycle {
    ignore_changes = [log_opts]
  }
}

# =============================================================================
# Containers: registries (from var.registries)
# =============================================================================

resource "docker_image" "registry" {
  count = length(local.registries) > 0 ? 1 : 0
  # artifact: type=image name=ghcr.io/distribution/distribution
  name = "ghcr.io/distribution/distribution:3.0.0@sha256:4ba3adf47f5c866e9a29288c758c5328ef03396cb8f5f6454463655fa8bc83e2"
}

resource "docker_container" "registry" {
  for_each = local.registries
  name     = "${local.registry_host_prefix[each.key]}.${local.domain_name}"
  image    = docker_image.registry[0].image_id
  restart  = "always"
  dynamic "labels" {
    for_each = local.common_labels
    content {
      label = labels.value.label
      value = labels.value.value
    }
  }
  labels {
    label = "role"
    value = "registry"
  }
  labels {
    label = "com.docker.compose.project"
    value = local.compose_project
  }
  # Extend the proxy manifest TTL from the 168h default to 720h (30d) to reduce
  # upstream revalidation churn on repeat cluster cycles while keeping manifests
  # fresh enough to pick up republished tags within a reasonable window.
  env = each.value.remote != null ? [
    "REGISTRY_PROXY_REMOTEURL=${each.value.remote}",
    "REGISTRY_PROXY_TTL=720h",
  ] : []
  dynamic "ports" {
    for_each = each.value.hostport != null && local.publish_ports ? [1] : []
    content {
      internal = 5000
      external = each.value.hostport
      protocol = "tcp"
    }
  }
  networks_advanced {
    name         = docker_network.main.name
    ipv4_address = local.registry_ips[each.key]
    gw_priority  = 0
  }
  volumes {
    host_path      = "${var.project_root}/.windsor/cache/docker/registries/${each.key}"
    container_path = "/var/lib/registry"
    read_only      = false
  }
  lifecycle {
    ignore_changes = [log_opts]
  }
}

# =============================================================================
# Container: git
# =============================================================================

resource "docker_container" "git" {
  count = var.enable_git ? 1 : 0
  name  = "git.${local.domain_name}"
  image = docker_image.git_livereload[0].image_id
  env = concat(
    [
      "GIT_PASSWORD=${var.git_password}",
      "GIT_USERNAME=${var.git_username}",
      "RSYNC_EXCLUDE=${var.git_rsync_exclude}",
      "RSYNC_INCLUDE=${var.git_rsync_include}",
      "RSYNC_PROTECT=${var.git_rsync_protect}",
      "VERIFY_SSL=false"
    ],
    var.webhook_enabled ? ["WEBHOOK_URL=${local.webhook_url}"] : []
  )
  restart = "always"
  dynamic "labels" {
    for_each = local.common_labels
    content {
      label = labels.value.label
      value = labels.value.value
    }
  }
  labels {
    label = "role"
    value = "git-repository"
  }
  labels {
    label = "com.docker.compose.project"
    value = local.compose_project
  }
  networks_advanced {
    name         = docker_network.main.name
    ipv4_address = local.git_ip
    gw_priority  = 0
  }
  volumes {
    host_path      = var.project_root
    container_path = "/repos/mount/${local.git_repo_name}"
    read_only      = false
  }
  lifecycle {
    ignore_changes = [log_opts]
  }
}
