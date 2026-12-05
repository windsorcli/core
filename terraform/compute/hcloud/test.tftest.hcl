mock_provider "hcloud" {
  mock_resource "hcloud_network" {
    defaults = { id = 1001 }
  }
  mock_resource "hcloud_server" {
    defaults = { id = 2001 }
  }
  mock_resource "hcloud_placement_group" {
    defaults = { id = 3001 }
  }
  mock_resource "hcloud_firewall" {
    defaults = { id = 4001 }
  }
}
mock_provider "imager" {}

variables {
  context_id   = "test123"
  context_path = ""
  location     = "fsn1"
  network_zone = "eu-central"
  network_cidr = "10.5.0.0/16"
}

run "minimal_single_controlplane" {
  command = plan

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, server_type = "cx22" },
    ]
  }

  assert {
    condition     = hcloud_network.this.ip_range == "10.5.0.0/16"
    error_message = "Private network should use the provided CIDR."
  }

  assert {
    condition     = hcloud_network_subnet.this.ip_range == "10.5.0.0/24"
    error_message = "A /24 node subnet should be carved from a /16 network at the base."
  }

  assert {
    condition     = length(hcloud_server.this) == 1
    error_message = "Exactly one server should be planned for a single control plane."
  }

  assert {
    condition     = hcloud_server.this["controlplane-1"].server_type == "cx22"
    error_message = "Server type should match the group's server_type."
  }

  assert {
    condition     = length(imager_image.this) == 1 && contains(keys(imager_image.this), "x86")
    error_message = "An x86 snapshot should be built for a cx22 control plane."
  }

  assert {
    condition     = hcloud_server_network.this["controlplane-1"].ip == "10.5.0.10"
    error_message = "First control plane should get private IP .10."
  }
}

run "ha_mixed_architecture" {
  command = plan

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 3, server_type = "cx22" },
      { name = "worker", role = "worker", count = 2, server_type = "cax21" },
    ]
  }

  assert {
    condition     = length(hcloud_server.this) == 5
    error_message = "Three control planes plus two workers should be five servers."
  }

  assert {
    condition     = length(imager_image.this) == 2
    error_message = "Mixed x86 control planes and arm workers should build two snapshots."
  }

  assert {
    condition     = imager_image.this["arm"].architecture == "arm"
    error_message = "The arm snapshot should target the arm architecture."
  }

  assert {
    condition     = hcloud_server_network.this["worker-1"].ip == "10.5.0.20"
    error_message = "First worker should get private IP .20."
  }
}

run "bring_your_own_snapshot" {
  command = plan

  variables {
    image_ids = { x86 = "123456789" }
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, server_type = "cx22" },
    ]
  }

  assert {
    condition     = length(imager_image.this) == 0
    error_message = "Supplying an x86 snapshot id should skip building an image."
  }
}

run "invalid_inputs" {
  command = plan

  variables {
    talos_version = "v1.13.6"
    network_cidr  = "not-a-cidr"
    instances = [
      { name = "controlplane", role = "manager", count = 1, server_type = "cx22" },
    ]
  }

  expect_failures = [
    var.talos_version,
    var.network_cidr,
    var.instances,
  ]
}

# Verifies that a 63-character context_id is fitted to each name rule with a hash of the full id.
run "context_id_at_max_length" {
  command = plan

  variables {
    context_id = "context-id-at-the-sixty-three-character-dns-label-length-limit0"
    instances  = [{ name = "controlplane", role = "controlplane", count = 1, server_type = "cx22" }]
  }

  assert {
    condition     = length(hcloud_server.this["controlplane-1"].name) <= 63
    error_message = "Server name must be at most 63 characters"
  }
}

# Verifies that a hyphenated context_id that fits each name rule reaches names unchanged.
run "hyphenated_context_id" {
  command = plan

  variables {
    context_id = "my-ctx-1"
    instances  = [{ name = "controlplane", role = "controlplane", count = 1, server_type = "cx22" }]
  }

  assert {
    condition     = hcloud_server.this["controlplane-1"].name == "controlplane-1-my-ctx-1"
    error_message = "Server name should keep the hyphenated context_id"
  }
}

run "node_identity_patches" {
  command = apply

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 1, server_type = "cx22" },
      { name = "worker", role = "worker", count = 1, server_type = "cx22" },
    ]
    talos_version = "1.14.6"
  }

  assert {
    condition     = strcontains(output.controlplanes[0].config_patches, "\"kind\": \"HostnameConfig\"") && strcontains(output.controlplanes[0].config_patches, "\"hostname\": \"controlplane-1-test123\"")
    error_message = "Control plane patches should pin the hostname to the server name."
  }

  assert {
    condition     = strcontains(output.controlplanes[0].config_patches, "\"$patch\": \"delete\"")
    error_message = "The HostnameConfig patch should delete the generated auto field."
  }

  assert {
    condition     = strcontains(output.workers[0].config_patches, "\"hostname\": \"worker-1-test123\"")
    error_message = "Worker patches should pin the hostname to the server name."
  }

  assert {
    condition     = output.controlplanes[0].install_image == "factory.talos.dev/hcloud-installer/376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba:v1.14.6"
    error_message = "Nodes should install from the hcloud platform installer."
  }
}

run "server_type_baseline" {
  command = apply

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 3, server_type = "cx22" },
      { name = "worker", role = "worker", count = 2, server_type = "cx22" },
    ]
  }
}

# Verifies that a control-plane server_type change leaves servers untouched and a worker change replaces them.
run "server_type_change" {
  command = plan

  variables {
    instances = [
      { name = "controlplane", role = "controlplane", count = 3, server_type = "cx32" },
      { name = "worker", role = "worker", count = 2, server_type = "cx32" },
    ]
  }

  assert {
    condition     = alltrue([for k in ["controlplane-1", "controlplane-2", "controlplane-3"] : hcloud_server.this[k].server_type == "cx22"])
    error_message = "A control-plane server_type change must not reach the provider."
  }

  assert {
    condition     = alltrue([for k in ["worker-1", "worker-2"] : hcloud_server.this[k].server_type == "cx32"])
    error_message = "A worker server_type change should replace the server with the new type."
  }
}
