# Documentation publishing workflow

`.github/workflows/docs-publish.yml` builds a caller repository's
`docs-site/` and publishes the result to a subdirectory in a documentation
site repository. The job runs only when `github.repository` matches the
`public_repo` input, so calls from a private mirror are skipped.

## Calling workflow

```yaml
jobs:
  docs:
    uses: Syntax-Syllogism/workflows/.github/workflows/docs-publish.yml@workflows/v3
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

`SITE_PAGES_TOKEN` is an organization secret, so the example's `secrets: inherit`
passes it to the reusable workflow.

| Secret | Purpose |
| --- | --- |
| `SITE_PAGES_TOKEN` | Push access to `site_repo`; the caller's `GITHUB_TOKEN` cannot write to an external repository. |
| `PACKAGES_READ_TOKEN` | Optional and unused since `workflows/v3`. The documentation theme installs from the public npm registry without credentials. |

The workflow detects a root Yarn or npm lockfile and installs root dependencies
when one is present. This supports repositories whose root TypeScript
configuration extends an installed package. It then installs dependencies in
`docs-site/`, builds the site, and publishes `docs-site/dist` to
`<tool_slug>/docs` on the site's `master` branch, preserving other published
files.

## Versions

- `workflows/v3`: installs everything from the public npm registry. No
  GitHub Packages scope mapping and no packages token. Callers' lockfiles must
  resolve `@syntax-syllogism/docs-theme` from `registry.npmjs.org`.
- `workflows/v1`: installs `@syntax-syllogism` packages from GitHub Packages with
  `PACKAGES_READ_TOKEN`.
