# compute/docker tests: minimal, full, complex edge (localhost endpoints, no cluster_nodes), negative (validation).
mock_provider "docker" {
  mock_resource "docker_network" {}
  mock_resource "docker_image" {}
  mock_resource "docker_volume" {}
  mock_resource "docker_container" {}
}

# Applies to every run below, so tests don't shell out to a real Docker daemon.
override_data {
  target = data.external.docker_host
  values = {
    result = {
      ncpu     = "4"
      memtotal = "17179869184"
    }
  }
}

# Applies to every run below: no existing cluster mounts unprefixed volumes.
override_data {
  target = data.external.unprefixed_volumes
  values = {
    result = {
      found = "false"
    }
  }
}

# Minimal: required for cluster path — context, network_cidr, create_network, cluster_nodes (1 cp, 0 workers). Default runtime colima.
run "minimal_configuration" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 2
        memory    = 2
        volumes   = []
        hostports = []
      }
      workers = {
        count     = 0
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 4
        memory    = 4
        volumes   = []
        hostports = []
      }
    }
  }

  assert {
    condition     = length(docker_network.main) == 1
    error_message = "Network should be created when create_network is true"
  }

  assert {
    condition     = docker_network.main[0].name == "windsor-test"
    error_message = "Network name should be windsor-{context}"
  }

  assert {
    condition     = length(docker_container.containers) == 1
    error_message = "One controlplane container when cluster_nodes has 1 cp, 0 workers"
  }

  assert {
    condition     = docker_container.containers["controlplane-1"].dns == null
    error_message = "dns should be unset when dns_servers is not provided (Docker's default embedded resolver)"
  }

  assert {
    condition     = docker_container.containers["controlplane-1"].cpus == "2.0"
    error_message = "Container cpus should match cluster_nodes.controlplanes.cpu"
  }

  assert {
    condition     = docker_container.containers["controlplane-1"].memory == 2048
    error_message = "Container memory (MB) should match cluster_nodes.controlplanes.memory (GB) * 1024"
  }

  assert {
    condition     = docker_container.containers["controlplane-1"].memory_swap == 4096
    error_message = "Container memory_swap (MB) should be twice memory, matching the value Docker reads back"
  }

  assert {
    condition     = length(output.controlplanes) == 1 && length(output.workers) == 0
    error_message = "controlplanes output length 1, workers length 0"
  }

  assert {
    condition     = output.network_name == "windsor-test"
    error_message = "network_name output should match created network"
  }

  assert {
    condition     = output.host_cpu == 4 && output.host_memory == 16
    error_message = "host_cpu/host_memory should come from the docker info override"
  }
}

# Full: multiple controlplanes and workers, docker-desktop runtime (localhost endpoints), custom network_cidr, hostports, volumes.
run "full_configuration" {
  command = plan

  variables {
    context        = "dev"
    network_cidr   = "10.20.0.0/16"
    create_network = true
    runtime        = "docker-desktop"
    dns_servers    = ["10.20.0.2"]
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 2
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 4
        memory    = 8
        volumes   = ["/host/var:/var/mnt/local"]
        hostports = ["8443:6443/tcp"]
      }
      workers = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 4
        memory    = 8
        volumes   = ["/host/data:/var/mnt/local"]
        hostports = []
      }
    }
  }

  assert {
    condition     = length(docker_container.containers) == 3
    error_message = "Two controlplanes and one worker container"
  }

  assert {
    condition     = length(output.controlplanes) == 2 && length(output.workers) == 1
    error_message = "controlplanes length 2, workers length 1"
  }

  assert {
    condition     = one(docker_network.main[0].ipam_config).subnet == "10.20.0.0/16"
    error_message = "Network CIDR should match variable"
  }

  assert {
    condition     = output.network_name == "windsor-dev"
    error_message = "network_name is windsor-{context}"
  }

  assert {
    condition     = alltrue([for c in docker_container.containers : contains(c.dns, "10.20.0.2")])
    error_message = "All node containers should get dns_servers when set"
  }

  assert {
    condition     = alltrue([for name, c in docker_container.containers : c.cpus == "4.0" if startswith(name, "controlplane-") || startswith(name, "worker-")])
    error_message = "Controlplane and worker containers should both get cpus == 4"
  }

  assert {
    condition     = docker_container.containers["worker-1"].memory == 8192
    error_message = "Worker container memory (MB) should match cluster_nodes.workers.memory (GB) * 1024"
  }
}

# Regression: a bare (colon-less) volume entry — the schema's own default for
# cluster.workers.volumes — must map host and container path to the same value,
# not an empty container_path.
run "bare_path_volume_entry" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 2
        memory    = 2
        volumes   = []
        hostports = []
      }
      workers = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 4
        memory    = 4
        volumes   = ["/var/mnt/local"]
        hostports = []
      }
    }
  }

  assert {
    condition     = contains([for v in docker_container.containers["worker-1"].volumes : v.container_path], "/var/mnt/local")
    error_message = "Bare volume entry must set container_path, not an empty string"
  }

  assert {
    condition     = contains([for v in docker_container.containers["worker-1"].volumes : v.host_path], "/var/mnt/local")
    error_message = "Bare volume entry must set host_path to the same value as container_path"
  }
}

# Complex: cluster_nodes = null yields no cluster containers; only instances when provided.
run "no_cluster_nodes_no_containers" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes  = null
    instances      = []
  }

  assert {
    condition     = length(docker_container.containers) == 0
    error_message = "No containers when cluster_nodes is null and instances is empty"
  }

  assert {
    condition     = length(output.controlplanes) == 0 && length(output.workers) == 0
    error_message = "controlplanes and workers outputs empty"
  }
}

# Regression: hostports applied only to first controlplane when no workers, only to first worker when workers exist (avoids port already allocated).
run "hostports_first_node_only" {
  command = plan

  variables {
    context        = "regress"
    network_cidr   = "10.30.0.0/16"
    create_network = true
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 2
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        hostports = ["8443:6443/tcp"]
      }
      workers = {
        count     = 0
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        hostports = []
      }
    }
  }

  assert {
    condition     = contains(output.container_ports["controlplane-1"], "8443:6443/tcp") && !contains(output.container_ports["controlplane-2"], "8443:6443/tcp")
    error_message = "controlplanes.hostports must apply only to first controlplane when no workers"
  }
}

run "hostports_first_worker_only" {
  command = plan

  variables {
    context        = "regress"
    network_cidr   = "10.30.0.0/16"
    create_network = true
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        hostports = []
      }
      workers = {
        count     = 2
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        hostports = ["9443:6443/tcp"]
      }
    }
  }

  assert {
    condition     = contains(output.container_ports["worker-1"], "9443:6443/tcp") && !contains(output.container_ports["worker-2"], "9443:6443/tcp")
    error_message = "workers.hostports must apply only to first worker"
  }
}

# Regression: runtime "docker" accepted and normalized to linux (aligned with workstation/docker).
run "runtime_docker_accepted" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    runtime        = "docker"
    cluster_nodes = {
      distribution  = "talos"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.11.5" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.11.5" }
    }
  }

  assert {
    condition     = length(docker_container.containers) == 1
    error_message = "runtime=docker should plan one container (normalized to linux)"
  }
}

# Negative: invalid cluster_nodes.distribution rejected.
# Talos 1.14+ mounts only /system/state, /var and /opt.
run "talos_114_volumes" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition = alltrue([
      for name in ["controlplane-1", "worker-1"] :
      toset([for v in docker_container.containers[name].volumes : v.container_path]) == toset(["/system/state", "/var", "/opt"])
    ])
    error_message = "Talos 1.14+ nodes must mount only /system/state, /var and /opt"
  }

  assert {
    condition     = !contains(keys(docker_volume.named), "test_controlplane_1_etc_kubernetes")
    error_message = "Talos 1.14+ must not create an /etc/kubernetes volume"
  }

  assert {
    condition = toset(keys(docker_volume.named)) == toset([
      "test_controlplane_1_system_state", "test_controlplane_1_var", "test_controlplane_1_opt",
      "test_worker_1_system_state", "test_worker_1_var", "test_worker_1_opt",
    ])
    error_message = "Talos 1.14+ must create exactly three prefixed volumes per node"
  }
}

# Talos below 1.14, or no version, keeps the /etc/cni, /etc/kubernetes and /usr/libexec/kubernetes volumes.
run "talos_pre_114_volumes" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "v1.13.11"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition     = toset([for v in docker_container.containers["controlplane-1"].volumes : v.container_path]) == toset(["/system/state", "/var", "/etc/cni", "/etc/kubernetes", "/usr/libexec/kubernetes", "/opt"])
    error_message = "Talos < 1.14 nodes must mount all six persisted paths"
  }
}

run "talos_unset_version_volumes" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition     = length(docker_container.containers["controlplane-1"].volumes) == 6
    error_message = "An unset version must keep the Talos < 1.14 volumes"
  }
}

run "invalid_version" {
  command         = plan
  expect_failures = [var.cluster_nodes]

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "latest"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }
}

run "invalid_version_suffix" {
  command         = plan
  expect_failures = [var.cluster_nodes]

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14abc"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }
}

run "prerelease_version_accepted" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "v1.14.0-beta.0"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.0-beta.0" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.0-beta.0" }
    }
  }

  assert {
    condition     = length(docker_container.containers["controlplane-1"].volumes) == 3
    error_message = "A 1.14 pre-release must use the Talos 1.14+ volumes"
  }
}

run "invalid_distribution" {
  command         = plan
  expect_failures = [var.cluster_nodes]

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      distribution  = "k3s"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.11.5" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.11.5" }
    }
  }
}

# Attached network: nodes take sequential IPs from start_ip.
run "start_ip_sets_first_node_ip" {
  command = plan

  variables {
    context        = "test"
    network_cidr   = "10.5.0.0/16"
    network_name   = "windsor-test"
    create_network = false
    start_ip       = "10.5.0.20"
    cluster_nodes = {
      distribution = "talos"
      controlplanes = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 2
        memory    = 2
        volumes   = []
        hostports = []
      }
      workers = {
        count     = 1
        image     = "ghcr.io/siderolabs/talos:v1.11.5"
        cpu       = 2
        memory    = 2
        volumes   = []
        hostports = []
      }
    }
  }

  assert {
    condition     = local.container_ipv4["controlplane-1"] == "10.5.0.20/16" && local.container_ipv4["worker-1"] == "10.5.0.21/16"
    error_message = "Nodes must take sequential IPs from start_ip"
  }
}

# Volumes carry the context_id, so two projects never share a volume.
run "volume_names_use_context_id" {
  command = plan

  variables {
    context        = "local"
    context_id     = "w4k9x2ab"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition = toset(keys(docker_volume.named)) == toset([
      "w4k9x2ab_controlplane_1_system_state", "w4k9x2ab_controlplane_1_var", "w4k9x2ab_controlplane_1_opt",
      "w4k9x2ab_worker_1_system_state", "w4k9x2ab_worker_1_var", "w4k9x2ab_worker_1_opt",
    ])
    error_message = "Talos volume names must start with the context_id"
  }

  assert {
    condition     = !contains(keys(docker_volume.named), "controlplane_1_system_state")
    error_message = "The unprefixed Talos volume names must not be created when context_id is set"
  }
}

# Two projects with the same context name get disjoint volumes.
run "volume_names_differ_per_context_id" {
  command = plan

  variables {
    context        = "local"
    context_id     = "wzzzzzzz"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition     = !contains(keys(docker_volume.named), "w4k9x2ab_controlplane_1_system_state")
    error_message = "A different context_id must give different volume names"
  }

  assert {
    condition     = contains(keys(docker_volume.named), "wzzzzzzz_controlplane_1_system_state")
    error_message = "Volume names must follow the context_id"
  }
}

# Without a context_id, the context name is the prefix.
run "volume_names_fall_back_to_context" {
  command = plan

  variables {
    context        = "local"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "v1.13.11"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition = toset(keys(docker_volume.named)) == toset([
      "local_controlplane_1_system_state", "local_controlplane_1_var", "local_controlplane_1_etc_cni",
      "local_controlplane_1_etc_kubernetes", "local_controlplane_1_usr_libexec_kubernetes", "local_controlplane_1_opt",
    ])
    error_message = "Without a context_id, Talos < 1.14 volume names must start with the context"
  }
}

# With no context_id and no context, the legacy unprefixed names remain.
run "volume_names_unprefixed_without_context" {
  command = plan

  variables {
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition     = toset(keys(docker_volume.named)) == toset(["controlplane_1_system_state", "controlplane_1_var", "controlplane_1_opt"])
    error_message = "Empty context_id and context must leave the volume names unprefixed"
  }
}

# Volumes a user names in cluster_nodes.volumes keep their name.
run "user_named_volume_not_prefixed" {
  command = plan

  variables {
    context        = "local"
    context_id     = "w4k9x2ab"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2", volumes = ["mydata:/data"] }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition     = contains(keys(docker_volume.named), "mydata")
    error_message = "A user-named volume must keep its name"
  }
}

# An existing cluster with unprefixed volumes keeps its volume names on upgrade.
run "existing_cluster_keeps_unprefixed_names" {
  command = plan

  override_data {
    target = data.external.unprefixed_volumes
    values = {
      result = {
        found = "true"
      }
    }
  }

  variables {
    context         = "local"
    context_id      = "w4k9x2ab"
    compose_project = "workstation-windsor-local"
    network_cidr    = "10.5.0.0/16"
    create_network  = true
    cluster_nodes = {
      version       = "1.14.2"
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
      workers       = { count = 1, image = "ghcr.io/siderolabs/talos:v1.14.2" }
    }
  }

  assert {
    condition = toset(keys(docker_volume.named)) == toset([
      "controlplane_1_system_state", "controlplane_1_var", "controlplane_1_opt",
      "worker_1_system_state", "worker_1_var", "worker_1_opt",
    ])
    error_message = "An existing cluster must keep its unprefixed volume names"
  }
}

# The check for unprefixed volumes filters on this project's compose label.
run "unprefixed_check_filters_on_compose_project" {
  command = plan

  variables {
    context         = "local"
    context_id      = "w4k9x2ab"
    compose_project = "workstation-windsor-local"
    network_cidr    = "10.5.0.0/16"
    create_network  = true
    cluster_nodes = {
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition     = strcontains(data.external.unprefixed_volumes[0].program[2], "label=com.docker.compose.project=workstation-windsor-local")
    error_message = "The unprefixed volume check must filter on the compose project label"
  }

  assert {
    condition     = data.external.unprefixed_volumes[0].program[0] == "sh"
    error_message = "The unprefixed volume check must use sh on unix"
  }
}

# Windows hosts run the check in PowerShell.
run "unprefixed_check_uses_powershell_on_windows" {
  command = plan

  variables {
    context        = "local"
    context_id     = "w4k9x2ab"
    os_type        = "windows"
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition     = data.external.unprefixed_volumes[0].program[0] == "powershell"
    error_message = "The unprefixed volume check must use PowerShell on windows"
  }
}

# Without a prefix there is nothing to migrate, so the check does not run.
run "unprefixed_check_skipped_without_prefix" {
  command = plan

  variables {
    network_cidr   = "10.5.0.0/16"
    create_network = true
    cluster_nodes = {
      controlplanes = { count = 1, image = "ghcr.io/siderolabs/talos:v1.13.11" }
      workers       = { count = 0, image = "ghcr.io/siderolabs/talos:v1.13.11" }
    }
  }

  assert {
    condition     = length(data.external.unprefixed_volumes) == 0
    error_message = "The unprefixed volume check must not run without a prefix"
  }
}
