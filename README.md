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

Decides once per run whether eligible private runs go to organization-managed
self-hosted runners or to a GitHub-hosted runner. Eligibility is limited to private pushes, manual
dispatches, and verified same-repository `pull_request` events. Public
repositories, fork or unverifiable PRs, `pull_request_target`, and other events
always use the fixed `ubuntu-latest` fallback without receiving the runner
token or calling the API. The checker itself always runs on `ubuntu-slim`.
For eligible runs, self-hosted is chosen only when at least `min_idle`
matching runners are **online and idle**; API failures use the configured
fallback and emit a warning.

```yaml
jobs:
  choose-runner:
    # Replace <full-commit-sha> with the immutable commit for workflows/v2.
    uses: Syntax-Syllogism/workflows/.github/workflows/choose-runner.yml@<full-commit-sha> # workflows/v2
    secrets:
      RUNNER_CHECK_TOKEN: ${{ secrets.RUNNER_CHECK_TOKEN }}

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
| `fallback` | `ubuntu-latest` | Hosted label otherwise for eligible events. Ineligible events always use fixed `ubuntu-latest`. |
| `min_idle` | `1` | Idle matching runners required. |

Outputs: `runs-on` (JSON, pass through `fromJSON`) and `self-hosted`
(`'true'`/`'false'`) for steps that differ between the two.

The optional `RUNNER_CHECK_TOKEN` secret is used only for eligible events. If
it is unavailable, or if the runner check fails, the workflow uses the
configured hosted fallback.

## Versioning

Consumers pin the full commit SHA for `workflows/v2` and include a version
comment, never a mutable tag or `master`:

```yaml
uses: Syntax-Syllogism/workflows/.github/workflows/choose-runner.yml@<full-commit-sha> # workflows/v2
```

The `workflows/v1` tag remains available for rollback. Consumers of v2 should
map only `RUNNER_CHECK_TOKEN` explicitly instead of using `secrets: inherit`.
