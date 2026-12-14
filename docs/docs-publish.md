# Documentation publishing workflow

`.github/workflows/docs-publish.yml` builds a caller repository's
`docs-site/` and publishes the result to a subdirectory in a documentation
site repository. The job runs only when `github.repository` matches the
`public_repo` input, so calls from a private mirror are skipped.

## Calling workflow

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

## Inputs

| Input | Required | Meaning |
| --- | --- | --- |
| `tool_slug` | yes | Destination subpath. The site serves the published files at `<tool_slug>/docs`. |
| `public_repo` | yes | `owner/name` of the public tool repository. The workflow runs only in this repository. |
| `site_repo` | yes | `owner/name` of the documentation site repository. |

## Secrets

Both secrets are set as organization secrets so the example's `secrets: inherit`
passes them to the reusable workflow.

| Secret | Purpose |
| --- | --- |
| `SITE_PAGES_TOKEN` | Push access to `site_repo`; the caller's `GITHUB_TOKEN` cannot write to an external repository. |
| `PACKAGES_READ_TOKEN` | `read:packages` for the `@syntax-syllogism` scope, used to install the private documentation theme. |

The workflow detects a root Yarn or npm lockfile and installs root dependencies
when one is present. This supports repositories whose root TypeScript
configuration extends an installed package. It then installs dependencies in
`docs-site/`, builds the site, and publishes `docs-site/dist` to
`<tool_slug>/docs` on the site's `master` branch, preserving other published
files.
