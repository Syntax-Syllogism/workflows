# Syntax & Syllogism shared workflows

Reusable GitHub Actions workflows for Syntax & Syllogism tool repositories.
This repository is public because public tool mirrors need to call its
workflows. Workflow definitions contain no credentials; callers pass required
secrets.

## Workflow documentation

- [`docs/choose-runner.md`](docs/choose-runner.md): runner eligibility,
  selection, caller configuration, inputs, outputs, and secrets.
- [`docs/docs-publish.md`](docs/docs-publish.md): documentation build and
  publishing inputs, secrets, and behavior.

The tooling that consumes these workflows lives in the private
`Syntax-Syllogism/tooling` repository.
