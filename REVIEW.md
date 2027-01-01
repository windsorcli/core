# Review rules

Core is a blueprint that running clusters upgrade to in place. CI tests an upgrade from `main` on a few local setups, so a cloud or metal upgrade can break with CI green.

Report as important:

- A change that a running cluster cannot take: a changed immutable field, a renamed or removed release or CRD, or a replaced node, volume, or load balancer.
- A Terraform change that destroys or recreates a stateful resource, or a renamed resource or module with no `moved` block.
- A missing or wrong `dependsOn` between Flux layers, for install or for destroy. A dependency cycle counts.
- A changed default in `contexts/_template`, its `schema.yaml`, or a Terraform variable that changes an existing context with no edit from the operator.
- A removed or renamed schema value, Terraform variable, output, or substitution that a context or another blueprint can use.
- A Terraform input or output with a credential and no `sensitive = true`, or a secret in a log, a support bundle, or a ConfigMap.
- A HelmRelease or chart source that breaks a MUST in `kustomize/GUIDELINES.md`.
- A test that now passes without a check of the behavior it names.

The shared workflow that `claude-code-review.yaml` calls sets the job conditions, permissions, concurrency, and credential scan. Do not report one as missing from the caller.

Do not review the content of `kustomize/crds/`, which `task vendor` writes from `vendor.yaml`.
