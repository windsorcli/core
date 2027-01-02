# Comments

These rules cover comments in every file. The facet and Terraform skills add stricter ones for their files.

- Say what the code does, then what would catch the reader out: an ordering constraint, a cycle, a surprising default, an upstream bug. Don't walk through the steps.
- In YAML and Terraform, comment only what the keys don't show. In scripts, put a comment above every function, starting with its name.
- Use direct words. Technical terms, contractions and fragments are fine.
- Write one block of four lines at most, with no empty comment lines. Only the block at the top of a file may be longer and have paragraphs.
- Describe the file as it stands, not the diff or its history. Don't reference ADRs.

```yaml
# longhorn/prometheus in resources, not install: avoids a csi-install <-> telemetry-install cycle.
resources:
  - dependsOn:
      - telemetry-install
    components:
      - longhorn/prometheus
```

```hcl
# The talos_machine_secrets is the cluster's CA keys and bootstrap token.
# It mints a new CA when recreated, and nodes that still hold the old one fail
# the TLS handshake, so destroy compute first.
resource "talos_machine_secrets" "this" {
```

# Tests

- A test of behavior on a cluster MUST be a Chainsaw step in `tests/e2e/`, not a shell script.
- A test that no CI leg can run on a cluster MUST stay a `promtool` or Python test that `task test:unit` runs.

# Commits

- The subject line MUST be a short imperative sentence (Conventional Commits format, as already used in this repo's history).
- The body MUST be omitted by default.
- The body MAY exist only to state a fact the diff itself cannot show: a live-verified result, an issue number, a measured number. It MUST NOT restate what the diff already shows.
- The body MUST NOT narrate the debugging process, alternatives considered, or tradeoffs weighed. That belongs in the PR discussion, never in permanent commit history.
