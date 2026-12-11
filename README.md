# Syntax & Syllogism shared workflows

Reusable GitHub Actions workflows for Syntax & Syllogism tool repositories.

This repository is **public on purpose**. GitHub does not allow a reusable
workflow stored in a private repository to be called from a public one, and our
tool repositories publish their public mirrors as public repositories. The
workflow definitions here contain no secrets — every credential is supplied by
the caller through `secrets: inherit`.

The tooling that consumes these workflows lives in the private
`Syntax-Syllogism/tooling` repository.

## `docs-publish.yml`

Builds a tool's `docs-site/` and publishes the result to a subdirectory of the
documentation site repository.

```yaml
jobs:
  docs:
    uses: Syntax-Syllogism/workflows/.github/workflows/docs-publish.yml@workflows/v1
    with:
      tool_slug: my-tool
      public_repo: Syntax-Syllogism/my-tool
      site_repo: Syntax-Syllogism/Syntax-Syllogism.github.io
    secrets: inherit
```

| Input | Required | Meaning |
| --- | --- | --- |
| `tool_slug` | yes | Destination subpath — the site serves `<tool_slug>/docs`. |
| `public_repo` | yes | `owner/name` of the public tool repository. |
| `site_repo` | yes | `owner/name` of the documentation site repository. |

Required secrets, both set as organization secrets so `secrets: inherit` is
enough:

| Secret | Purpose |
| --- | --- |
| `SITE_PAGES_TOKEN` | Push access to `site_repo`. `GITHUB_TOKEN` cannot write to an external repository. |
| `PACKAGES_READ_TOKEN` | `read:packages` for the `@syntax-syllogism` scope, to install the private docs theme. A repository's own `GITHUB_TOKEN` cannot read packages published from a different repository. |

The job is guarded by `github.repository == inputs.public_repo`, so the same
caller workflow is a no-op when it runs on a private mirror.

## `choose-runner.yml`

Decides once per run whether jobs go to the org's local self-hosted runners
(runner group `local-ci`, label `ss-local`, private repositories only) or to a
GitHub-hosted runner. Self-hosted is chosen only when at least `min_idle`
matching runners are **online and idle**; any API failure falls back to hosted
and emits a `::warning::` so an expired token is visible.

```yaml
jobs:
  choose-runner:
    uses: Syntax-Syllogism/workflows/.github/workflows/choose-runner.yml@workflows/v1
    secrets: inherit

  ci:
    needs: choose-runner
    runs-on: ${{ fromJSON(needs.choose-runner.outputs.runs-on) }}
    timeout-minutes: 30

  # Matrix jobs: route only the Linux leg. A non-empty JSON array is truthy, so
  # `&&`/`||` picks the self-hosted labels for ubuntu and matrix.os otherwise.
  test:
    needs: choose-runner
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest]
    runs-on: ${{ (matrix.os == 'ubuntu-latest' && fromJSON(needs.choose-runner.outputs.runs-on)) || matrix.os }}
```

| Input | Default | Meaning |
| --- | --- | --- |
| `labels` | `["self-hosted", "ss-local"]` | JSON label set for the self-hosted choice. |
| `fallback` | `ubuntu-latest` | Hosted label otherwise. |
| `min_idle` | `1` | Idle matching runners required. |
| `check_runs_on` | `ubuntu-slim` | Hosted runner that runs the check itself. |

Outputs: `runs-on` (JSON, pass through `fromJSON`) and `self-hosted`
(`'true'`/`'false'`) for steps that differ between the two.

| Secret / variable | Purpose |
| --- | --- |
| `RUNNER_CHECK_TOKEN` (org secret, Actions **and** Dependabot) | Fine-grained PAT, org permission *Self-hosted runners: Read-only*. |
| `SS_SELF_HOSTED` (org variable) | Kill switch: anything but `true` forces hosted without calling the API. |

The runner host itself (image, compose file, setup) lives in
`Syntax-Syllogism/tooling` under `runner/`.

## Versioning

Consumers pin the moving major tag, never `master`:

```yaml
uses: Syntax-Syllogism/workflows/.github/workflows/docs-publish.yml@workflows/v1
```

Re-point `workflows/v1` for backward-compatible changes. Cut `workflows/v2`
for any change to the inputs or secrets contract.
