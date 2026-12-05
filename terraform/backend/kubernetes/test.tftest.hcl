mock_provider "kubernetes" {}

# Verifies that the module creates the configured state namespace.
run "creates_namespace" {
  command = plan

  variables {
    namespace = "system-terraform"
  }

  assert {
    condition     = kubernetes_namespace_v1.this.metadata[0].name == "system-terraform"
    error_message = "Namespace should match the namespace input"
  }
}

# Verifies that invalid namespace names are rejected.
run "invalid_namespace" {
  command = plan

  expect_failures = [
    var.namespace,
  ]

  variables {
    namespace = "System_Terraform"
  }
}

# Verifies that a relative config_path resolves from project_root.
run "relative_config_path" {
  command = plan

  variables {
    namespace    = "system-terraform"
    project_root = "/work/loft"
    config_path  = "contexts/home/.kube/config"
  }

  assert {
    condition     = local.config_path == "/work/loft/contexts/home/.kube/config"
    error_message = "Relative config_path should resolve from project_root"
  }
}

# Verifies that an absolute config_path stays unchanged.
run "absolute_config_path" {
  command = plan

  variables {
    namespace    = "system-terraform"
    project_root = "/work/loft"
    config_path  = "/etc/kube/config"
  }

  assert {
    condition     = local.config_path == "/etc/kube/config"
    error_message = "Absolute config_path should stay unchanged"
  }
}

# Verifies that a home-relative config_path stays unchanged.
run "home_config_path" {
  command = plan

  variables {
    namespace    = "system-terraform"
    project_root = "/work/loft"
    config_path  = "~/.kube/config"
  }

  assert {
    condition     = local.config_path == "~/.kube/config"
    error_message = "Home-relative config_path should stay unchanged"
  }
}

# Verifies that a Windows drive config_path stays unchanged.
run "windows_config_path" {
  command = plan

  variables {
    namespace    = "system-terraform"
    project_root = "C:/work/loft"
    config_path  = "C:/kube/config"
  }

  assert {
    condition     = local.config_path == "C:/kube/config"
    error_message = "Windows drive config_path should stay unchanged"
  }
}

# Verifies that an empty config_path stays empty.
run "empty_config_path" {
  command = plan

  variables {
    namespace    = "system-terraform"
    project_root = "/work/loft"
  }

  assert {
    condition     = local.config_path == ""
    error_message = "Empty config_path should stay empty"
  }
}
