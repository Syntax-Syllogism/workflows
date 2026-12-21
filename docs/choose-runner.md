# Choose runner workflow

`.github/workflows/choose-runner.yml` selects a runner once per reusable
workflow run. The checker always runs on `ubuntu-slim`. It selects an
organization-managed self-hosted runner only for eligible runs and when enough
matching runners are online and idle; otherwise, it uses a GitHub-hosted
runner.

## Eligibility and fallback

Only these events in a private repository are eligible for the runner check:

- `push`
- `workflow_dispatch`
- `pull_request` when the base repository and head repository both match the
  current repository and GitHub reports the head as not a fork

All other events, public repositories, and unverifiable pull requests go
directly to the fixed `ubuntu-latest` / `windows-latest` fallbacks. They do not
receive `RUNNER_CHECK_TOKEN`, and the workflow does not call the runner API for
them.

For eligible events, `SS_SELF_HOSTED` must equal `true`, the optional token
must be available, and the organization runner API must return successfully.
Otherwise, the workflow uses the configured `fallback` and `windows_fallback`;
disabled runners, missing credentials, and API failures produce hosted
selections. API failures emit a warning. The default self-hosted labels are
`self-hosted` + `ss-local` for Linux and `self-hosted` + `ss-win` for Windows,
evaluated from a single runner API response.

## Calling workflow

Pin to a full commit SHA. Map only the required secret explicitly rather
than inheriting every caller secret:

```yaml
jobs:
  choose-runner:
    uses: Syntax-Syllogism/workflows/.github/workflows/choose-runner.yml@<full-commit-sha> # workflows/v4
    secrets:
      RUNNER_CHECK_TOKEN: ${{ secrets.RUNNER_CHECK_TOKEN }}

  ci:
    needs: choose-runner
    runs-on: ${{ fromJSON(needs.choose-runner.outputs.runs-on) }}

  windows:
    needs: choose-runner
    runs-on: ${{ fromJSON(needs.choose-runner.outputs.windows-runs-on) }}
```

For a matrix that routes both Linux and Windows legs to local runners when idle:

```yaml
test:
  needs: choose-runner
  strategy:
    matrix:
      os: [ubuntu-latest, windows-latest]
  runs-on: ${{ (matrix.os == 'ubuntu-latest' && fromJSON(needs.choose-runner.outputs.runs-on)) || (matrix.os == 'windows-latest' && fromJSON(needs.choose-runner.outputs.windows-runs-on)) || matrix.os }}
```

## Inputs and outputs

| Input | Default | Meaning |
| --- | --- | --- |
| `labels` | `["self-hosted", "ss-local"]` | JSON label set required for the Linux self-hosted choice. |
| `fallback` | `ubuntu-latest` | Hosted Linux runner for eligible events when self-hosted cannot be selected. Ineligible events always use fixed `ubuntu-latest`. |
| `min_idle` | `1` | Minimum number of matching online and idle Linux runners required. |
| `windows_labels` | `["self-hosted", "ss-win"]` | JSON label set required for the Windows self-hosted choice. |
| `windows_fallback` | `windows-latest` | Hosted Windows runner for eligible events when self-hosted cannot be selected. Ineligible events always use fixed `windows-latest`. |
| `windows_min_idle` | `1` | Minimum number of matching online and idle Windows runners required. |

The `runs-on` and `windows-runs-on` outputs are JSON and should be passed
through `fromJSON`. The `self-hosted` and `windows-self-hosted` outputs are the
string `'true'` or `'false'` for conditional steps.

## Secrets and variables

| Name | Purpose |
| --- | --- |
| `RUNNER_CHECK_TOKEN` (optional caller secret) | Used only by the gated availability check to read organization self-hosted runner status. If unavailable, the workflow falls back to hosted. |
| `SS_SELF_HOSTED` (organization or repository variable) | Kill switch. Anything other than `true` forces the hosted fallback without an API call. |

The organization runner host configuration is maintained in the private
`Syntax-Syllogism/tooling` repository under `runner/`.

The `workflows/v1` tag remains available for rollback. Consumers of v2 should
use the immutable full commit SHA shown in the caller example.
