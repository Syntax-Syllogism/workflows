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
| `tool_slug` | yes | Destination subpath. Must match `^[a-z0-9]+(-[a-z0-9]+)*$` (single segment, lowercase ASCII letters/digits with optional single hyphens). The site serves the published files at `<tool_slug>/docs`. |
| `public_repo` | yes | `owner/name` of the public tool repository. The workflow runs only in this repository. |
| `site_repo` | yes | `owner/name` of the documentation site repository. |

## Secrets

`SITE_PAGES_TOKEN` is an organization secret, so the example's `secrets: inherit`
passes it to the reusable workflow.

| Secret | Purpose |
| --- | --- |
| `SITE_PAGES_TOKEN` | Push access to `site_repo`; the caller's `GITHUB_TOKEN` cannot write to an external repository. |
| `PACKAGES_READ_TOKEN` | Optional and unused since `workflows/v3`. The documentation theme installs from the public npm registry without credentials. |

## Execution and publishing guarantees

1. The workflow validates `tool_slug` before installing dependencies or
   building. Empty values, `.`, `..`, slashes, path traversal, whitespace,
   newlines, leading or trailing hyphens, uppercase letters, and other invalid
   characters fail immediately without touching `site_repo`.
2. It detects a root Yarn or npm lockfile and installs root dependencies when
   one is present. This supports repositories whose root TypeScript
   configuration extends an installed package.
3. It installs dependencies in `docs-site/` and runs `npm run build`.
4. After the build succeeds, it verifies that `docs-site/dist` exists, is a
   real directory (not a symlink), and contains at least one non-empty file
   outside `.git`. Failed or empty builds stop before checking out or
   modifying `site_repo`.
5. It checks out `site_repo`'s `master` branch using `SITE_PAGES_TOKEN`,
   re-validates `tool_slug` and `docs-site/dist`, and verifies that neither
   `<tool_slug>` nor `<tool_slug>/docs` is a symlink or non-directory.
6. It replaces **only** `<tool_slug>/docs` using `rsync -rlp --checksum --delete
   --exclude='.git'`, removing stale generated files inside that subtree
   (such as old Pagefind assets, old hashed CSS, and deleted pages) without
   affecting sibling landing pages, other products, or any path outside
   `<tool_slug>/docs`. Using `--checksum` ensures same-size edits with matching
   timestamps are still updated.
7. It force-adds (`git add -f -A`) and commits only `<tool_slug>/docs` with
   explicit pathspecs so the published subtree matches the build output even
   when `site_repo` has ignore rules (such as `*.map`). If the rebuilt subtree
   matches what is already published, no commit or push is made.
8. Pushing to `site_repo`'s `master` branch never force-pushes. Because GitHub
   Actions concurrency groups are scoped to the caller repository, two product
   repositories can start from the same `master` tip. On a push failure, the
   workflow fetches `origin master` (unshallowing the shallow checkout first so
   ancestry checks have complete history) and retries up to 5 attempts **only**
   when all of the following hold:
   - `origin/master` actually moved ahead of the commit the publisher built on
     (otherwise the failure is treated as non-race and fails immediately).
   - The previous base commit is still an ancestor of the fetched tip (diverged
     or rewritten history fails safely without resetting or retrying).
   - `<tool_slug>/docs` did not change between the previous base and the
     fetched tip, checked via both the direct subtree diff (catching merges that
     keep a side branch's older docs tree) and full history with merge
     simplification (catching changes that were later reverted without tripping
     on disjoint merges of branches forked before the base commit). Overlapping
     subtree changes fail safely without overwriting the newer commit.
   On each safe retry, the checkout resets to the newer `origin/master` tip,
   re-verifies that `<tool_slug>` and `<tool_slug>/docs` are real directories,
   re-applies `<tool_slug>/docs`, commits, and pushes again. Exhausting all 5
   attempts fails cleanly.

## Versions

- Current `master`: replaces only the validated `<tool_slug>/docs` subtree
  after a successful non-empty build (using `actions/checkout` and
  `rsync --delete` instead of `peaceiris/actions-gh-pages`).
- `workflows/v3`: installs everything from the public npm registry. No
  GitHub Packages scope mapping and no packages token. Callers' lockfiles must
  resolve `@syntax-syllogism/docs-theme` from `registry.npmjs.org`.
- `workflows/v1`: installs `@syntax-syllogism` packages from GitHub Packages with
  `PACKAGES_READ_TOKEN`.
