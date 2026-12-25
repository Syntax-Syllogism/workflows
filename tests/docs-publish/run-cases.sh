#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
workflow="$root/.github/workflows/docs-publish.yml"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Extract the actual run scripts from the reusable workflow so tests verify
# the shipped logic directly.
extract_step() {
  local step_name=$1 out=$2
  awk -v name="name: $step_name" '
    $0 ~ ("^[[:space:]]*- " name "$") { found=1; next }
    found && /^[[:space:]]*- / { exit }
    found && /^        run: \|$/ { inrun=1; next }
    inrun && /^          / { sub(/^          /, ""); print; next }
    inrun && /^$/ { print; next }
    inrun { exit }
  ' "$workflow" > "$out"
  test -s "$out"
}

extract_step 'Validate tool slug' "$tmp/validate-slug.sh"
extract_step 'Verify built docs output' "$tmp/verify-dist.sh"
extract_step 'Replace product docs subtree' "$tmp/publish.sh"

# Structural guards against the workflow YAML.
if grep -q 'peaceiris/actions-gh-pages' "$workflow"; then
  echo 'docs-publish.yml must not use peaceiris/actions-gh-pages' >&2
  exit 1
fi
if grep -q 'keep_files:' "$workflow"; then
  echo 'docs-publish.yml must not rely on keep_files' >&2
  exit 1
fi
if awk '/run: \|/{inrun=1; next} /^      - /{inrun=0} inrun' "$workflow" | grep -q 'inputs\.tool_slug'; then
  echo 'docs-publish.yml must pass inputs.tool_slug via env, not interpolate it in run scripts' >&2
  exit 1
fi
if grep -E '^[[:space:]]*(-\s+)?uses:' "$workflow" | grep -vqE '@[0-9a-f]{40}([[:space:]]|$)'; then
  echo 'docs-publish.yml must pin every action to a full commit SHA' >&2
  exit 1
fi
validate_line=$(grep -n 'name: Validate tool slug' "$workflow" | cut -d: -f1)
build_line=$(grep -n 'run: npm run build' "$workflow" | cut -d: -f1)
verify_line=$(grep -n 'name: Verify built docs output' "$workflow" | cut -d: -f1)
checkout_site_line=$(grep -n 'name: Checkout documentation site' "$workflow" | cut -d: -f1)
publish_line=$(grep -n 'name: Replace product docs subtree' "$workflow" | cut -d: -f1)
test "$validate_line" -lt "$build_line"
test "$build_line" -lt "$verify_line"
test "$verify_line" -lt "$checkout_site_line"
test "$checkout_site_line" -lt "$publish_line"
grep -q 'ref: master' "$workflow"
grep -q 'token: \${{ secrets\.SITE_PAGES_TOKEN }}' "$workflow"
grep -q 'required: false' "$workflow"

# Helper: create a seeded bare origin repo and matching clone.
seed_site_repo() {
  local dir=$1
  rm -rf "$dir"
  mkdir -p "$dir/origin.git"
  git init --bare -b master "$dir/origin.git" >/dev/null
  git clone -q "$dir/origin.git" "$dir/work"
  git -C "$dir/work" checkout -qb master
  git -C "$dir/work" config user.name 'test-user'
  git -C "$dir/work" config user.email 'test@example.com'

  mkdir -p \
    "$dir/work/alpha/docs/_astro" \
    "$dir/work/alpha/docs/pagefind/fragment" \
    "$dir/work/alpha/docs/removed" \
    "$dir/work/beta/docs/_astro" \
    "$dir/work/beta/docs/pagefind"

  printf '<html>root</html>\n' > "$dir/work/index.html"
  printf '<html>alpha landing</html>\n' > "$dir/work/alpha/index.html"
  printf 'alpha-hero-bytes\n' > "$dir/work/alpha/hero.png"
  printf '<html>alpha old docs</html>\n' > "$dir/work/alpha/docs/index.html"
  printf '.old { color: red; }\n' > "$dir/work/alpha/docs/_astro/style.oldhash.css"
  printf 'stale pagefind ui\n' > "$dir/work/alpha/docs/pagefind/pagefind-ui.js"
  printf 'stale fragment\n' > "$dir/work/alpha/docs/pagefind/fragment/en_old.pf_fragment"
  printf '<html>removed</html>\n' > "$dir/work/alpha/docs/removed/index.html"
  printf '<html>beta landing</html>\n' > "$dir/work/beta/index.html"
  printf '<html>beta docs</html>\n' > "$dir/work/beta/docs/index.html"
  printf '.beta { color: blue; }\n' > "$dir/work/beta/docs/_astro/beta.hash.css"
  printf 'beta pagefind ui\n' > "$dir/work/beta/docs/pagefind/pagefind-ui.js"

  git -C "$dir/work" add -A
  git -C "$dir/work" commit -qm 'seed site'
  git -C "$dir/work" push -q origin master
}

make_dist() {
  local dir=$1 marker=$2
  rm -rf "$dir"
  mkdir -p "$dir/_astro" "$dir/pagefind/fragment"
  printf '<html>alpha docs %s</html>\n' "$marker" > "$dir/index.html"
  printf '.new { color: green; }\n' > "$dir/_astro/style.newhash.css"
  printf 'new fragment %s\n' "$marker" > "$dir/pagefind/fragment/en_new.pf_fragment"
}

origin_head() {
  git -C "$1/origin.git" rev-parse master
}

# 1. Valid slugs pass Validate tool slug.
for slug in sfd flow-delta my-tool-2 a 123; do
  TOOL_SLUG="$slug" bash "$tmp/validate-slug.sh"
done

# 2. Invalid slugs are rejected by BOTH Validate tool slug and Replace product docs subtree.
seed_site_repo "$tmp/invalid-slug"
make_dist "$tmp/invalid-slug-dist" 'v1'
before_sha=$(origin_head "$tmp/invalid-slug")

invalid_slugs=(
  ''
  '.'
  '..'
  '../other'
  'a/b'
  '/abs'
  'trailing/'
  'back\slash'
  ' leading'
  'trailing '
  'has space'
  '-leading-dash'
  'trailing-dash-'
  'double--dash'
  'Upper'
  'under_score'
  'dot.name'
  'semi;colon'
  $'newline\nslug'
  $'trailing\n'
)
for bad in "${invalid_slugs[@]}"; do
  if TOOL_SLUG="$bad" bash "$tmp/validate-slug.sh" 2>/dev/null; then
    echo "validate-slug.sh unexpectedly accepted invalid slug: $(printf '%q' "$bad")" >&2
    exit 1
  fi
  if TOOL_SLUG="$bad" SOURCE_DIR="$tmp/invalid-slug-dist" SITE_DIR="$tmp/invalid-slug/work" \
    SOURCE_SHA=0123456789abcdef bash "$tmp/publish.sh" 2>/dev/null; then
    echo "publish.sh unexpectedly accepted invalid slug: $(printf '%q' "$bad")" >&2
    exit 1
  fi
done
test "$(origin_head "$tmp/invalid-slug")" = "$before_sha"
test -z "$(git -C "$tmp/invalid-slug/work" status --porcelain)"

# 3. Missing, empty, zero-byte, .git-only, and symlinked build output are rejected safely.
mkdir -p "$tmp/empty-dist"
mkdir -p "$tmp/empty-subdir-dist/nested"
mkdir -p "$tmp/zero-byte-dist"
: > "$tmp/zero-byte-dist/index.html"
mkdir -p "$tmp/git-only-dir-dist/.git"
printf '[core]\n\tbare = false\n' > "$tmp/git-only-dir-dist/.git/config"
mkdir -p "$tmp/nested-git-only-dist/sub/.git"
printf '[core]\n\tbare = false\n' > "$tmp/nested-git-only-dist/sub/.git/config"
mkdir -p "$tmp/git-file-only-dist"
printf 'gitdir: ../.git/worktrees/dist\n' > "$tmp/git-file-only-dist/.git"
ln -s "$tmp/invalid-slug-dist" "$tmp/symlink-dist"

for bad_src in \
  "$tmp/missing-dist" \
  "$tmp/empty-dist" \
  "$tmp/empty-subdir-dist" \
  "$tmp/zero-byte-dist" \
  "$tmp/git-only-dir-dist" \
  "$tmp/nested-git-only-dist" \
  "$tmp/git-file-only-dist" \
  "$tmp/symlink-dist"; do
  if SOURCE_DIR="$bad_src" bash "$tmp/verify-dist.sh" 2>/dev/null; then
    echo "verify-dist.sh unexpectedly accepted build dir: $bad_src" >&2
    exit 1
  fi
  if TOOL_SLUG=alpha SOURCE_DIR="$bad_src" SITE_DIR="$tmp/invalid-slug/work" \
    SOURCE_SHA=0123456789abcdef bash "$tmp/publish.sh" 2>/dev/null; then
    echo "publish.sh unexpectedly accepted build dir: $bad_src" >&2
    exit 1
  fi
done
test "$(origin_head "$tmp/invalid-slug")" = "$before_sha"
test -z "$(git -C "$tmp/invalid-slug/work" status --porcelain)"
test -f "$tmp/invalid-slug/work/alpha/docs/pagefind/pagefind-ui.js"

# 4. Symlinked or non-directory target paths are rejected without touching siblings.
seed_site_repo "$tmp/symlink-parent"
rm -rf "$tmp/symlink-parent/work/alpha"
ln -s beta "$tmp/symlink-parent/work/alpha"
before_parent=$(origin_head "$tmp/symlink-parent")
if TOOL_SLUG=alpha SOURCE_DIR="$tmp/invalid-slug-dist" SITE_DIR="$tmp/symlink-parent/work" \
  bash "$tmp/publish.sh" 2>/dev/null; then
  echo 'publish.sh unexpectedly followed symlinked parent directory' >&2
  exit 1
fi
test "$(origin_head "$tmp/symlink-parent")" = "$before_parent"
grep -qx '<html>beta docs</html>' "$tmp/symlink-parent/work/beta/docs/index.html"

seed_site_repo "$tmp/symlink-docs"
rm -rf "$tmp/symlink-docs/work/alpha/docs"
ln -s ../beta/docs "$tmp/symlink-docs/work/alpha/docs"
before_docs=$(origin_head "$tmp/symlink-docs")
if TOOL_SLUG=alpha SOURCE_DIR="$tmp/invalid-slug-dist" SITE_DIR="$tmp/symlink-docs/work" \
  bash "$tmp/publish.sh" 2>/dev/null; then
  echo 'publish.sh unexpectedly followed symlinked docs directory' >&2
  exit 1
fi
test "$(origin_head "$tmp/symlink-docs")" = "$before_docs"
grep -qx '<html>beta docs</html>' "$tmp/symlink-docs/work/beta/docs/index.html"

seed_site_repo "$tmp/file-docs"
rm -rf "$tmp/file-docs/work/alpha/docs"
printf 'not a directory\n' > "$tmp/file-docs/work/alpha/docs"
before_file=$(origin_head "$tmp/file-docs")
if TOOL_SLUG=alpha SOURCE_DIR="$tmp/invalid-slug-dist" SITE_DIR="$tmp/file-docs/work" \
  bash "$tmp/publish.sh" 2>/dev/null; then
  echo 'publish.sh unexpectedly overwrote a non-directory docs path' >&2
  exit 1
fi
test "$(origin_head "$tmp/file-docs")" = "$before_file"

# 5. Update alpha docs in a site with two products and sibling landing pages.
seed_site_repo "$tmp/update"
make_dist "$tmp/update-dist" 'v2'
before_update=$(origin_head "$tmp/update")
git clone -q "$tmp/update/origin.git" "$tmp/update/before-snapshot"

TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" SITE_DIR="$tmp/update/work" \
  SOURCE_SHA=abcdef0123456789abcdef0123456789abcdef01 \
  bash "$tmp/publish.sh" >/dev/null

after_update=$(origin_head "$tmp/update")
test "$after_update" != "$before_update"
git clone -q "$tmp/update/origin.git" "$tmp/update/verify"

# Only paths under alpha/docs/ may change.
changed=$(git -C "$tmp/update/verify" diff --name-only "$before_update" "$after_update")
test -n "$changed"
while IFS= read -r path; do
  case "$path" in
    alpha/docs/*) ;;
    *)
      echo "publish modified path outside alpha/docs/: $path" >&2
      exit 1
      ;;
  esac
done <<< "$changed"

# New content present; stale Pagefind assets, old hashed CSS, and removed pages deleted.
grep -qx '<html>alpha docs v2</html>' "$tmp/update/verify/alpha/docs/index.html"
grep -qx '.new { color: green; }' "$tmp/update/verify/alpha/docs/_astro/style.newhash.css"
grep -qx 'new fragment v2' "$tmp/update/verify/alpha/docs/pagefind/fragment/en_new.pf_fragment"
test ! -e "$tmp/update/verify/alpha/docs/_astro/style.oldhash.css"
test ! -e "$tmp/update/verify/alpha/docs/pagefind/pagefind-ui.js"
test ! -e "$tmp/update/verify/alpha/docs/pagefind/fragment/en_old.pf_fragment"
test ! -e "$tmp/update/verify/alpha/docs/removed"

# Sibling landing page, root landing page, and other product are byte-identical.
cmp "$tmp/update/before-snapshot/index.html" "$tmp/update/verify/index.html"
cmp "$tmp/update/before-snapshot/alpha/index.html" "$tmp/update/verify/alpha/index.html"
cmp "$tmp/update/before-snapshot/alpha/hero.png" "$tmp/update/verify/alpha/hero.png"
diff -ru "$tmp/update/before-snapshot/beta" "$tmp/update/verify/beta"

# 6. Re-publishing identical output does not create an empty commit.
TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" SITE_DIR="$tmp/update/work" \
  SOURCE_SHA=1111111111111111111111111111111111111111 \
  bash "$tmp/publish.sh" >/dev/null
test "$(origin_head "$tmp/update")" = "$after_update"

# 7. First-time publish for a new product creates only gamma/docs/.
make_dist "$tmp/gamma-dist" 'gamma-v1'
TOOL_SLUG=gamma SOURCE_DIR="$tmp/gamma-dist" SITE_DIR="$tmp/update/work" \
  SOURCE_SHA=2222222222222222222222222222222222222222 \
  bash "$tmp/publish.sh" >/dev/null
after_gamma=$(origin_head "$tmp/update")
test "$after_gamma" != "$after_update"
git -C "$tmp/update/verify" pull -q origin master
gamma_changed=$(git -C "$tmp/update/verify" diff --name-only "$after_update" "$after_gamma")
test -n "$gamma_changed"
while IFS= read -r path; do
  case "$path" in
    gamma/docs/*) ;;
    *)
      echo "new product publish modified path outside gamma/docs/: $path" >&2
      exit 1
      ;;
  esac
done <<< "$gamma_changed"
grep -qx '<html>alpha docs gamma-v1</html>' "$tmp/update/verify/gamma/docs/index.html"
diff -ru "$tmp/update/before-snapshot/beta" "$tmp/update/verify/beta"

# 8. Structural guard: verify build/validate/checkout/publish steps keep default
# success() gating and cannot run after a failed build or validation.
extract_step_yaml() {
  local step_name=$1 out=$2
  awk -v name="name: $step_name" '
    $0 ~ ("^[[:space:]]*- " name "$") { found=1; print; next }
    found && /^[[:space:]]*- / { exit }
    found { print }
  ' "$workflow" > "$out"
  test -s "$out"
}

for gated_step in \
  'Validate tool slug' \
  'Verify built docs output' \
  'Checkout documentation site' \
  'Replace product docs subtree'; do
  step_yaml="$tmp/step-yaml.yml"
  extract_step_yaml "$gated_step" "$step_yaml"
  if grep -Eq '^[[:space:]]+if:' "$step_yaml"; then
    echo "step '$gated_step' must keep default success() gating (no if: override)" >&2
    exit 1
  fi
  if grep -Eq '^[[:space:]]+continue-on-error:' "$step_yaml"; then
    echo "step '$gated_step' must not set continue-on-error" >&2
    exit 1
  fi
done
if grep -Eq '^[[:space:]]+continue-on-error:' "$workflow"; then
  echo 'docs-publish.yml must not set continue-on-error' >&2
  exit 1
fi
if grep -Eq '\b(always|failure|cancelled)\(' "$workflow"; then
  echo 'docs-publish.yml must not override failure gating with always()/failure()/cancelled()' >&2
  exit 1
fi

# 9. Same-size, same-timestamp content edit must still be replaced (--checksum).
seed_site_repo "$tmp/checksum"
make_dist "$tmp/checksum-dist" 'v1'
printf 'aaaa-bbbb\n' > "$tmp/checksum/work/alpha/docs/same.txt"
printf 'xxxx-yyyy\n' > "$tmp/checksum-dist/same.txt"
git -C "$tmp/checksum/work" add -A -- alpha/docs/same.txt
git -C "$tmp/checksum/work" commit -qm 'add same-size file'
git -C "$tmp/checksum/work" push -q origin master
touch -d '2025-01-01 00:00:00 UTC' "$tmp/checksum/work/alpha/docs/same.txt" "$tmp/checksum-dist/same.txt"
before_checksum=$(origin_head "$tmp/checksum")
TOOL_SLUG=alpha SOURCE_DIR="$tmp/checksum-dist" SITE_DIR="$tmp/checksum/work" \
  bash "$tmp/publish.sh" >/dev/null
after_checksum=$(origin_head "$tmp/checksum")
test "$after_checksum" != "$before_checksum"
git clone -q "$tmp/checksum/origin.git" "$tmp/checksum/verify"
test "$(cat "$tmp/checksum/verify/alpha/docs/same.txt")" = 'xxxx-yyyy'

# 10. Ignored files (e.g. *.map) matching destination .gitignore are still published,
# and deletions of previously tracked files are still staged.
seed_site_repo "$tmp/ignored"
printf '*.map\n' > "$tmp/ignored/work/.gitignore"
git -C "$tmp/ignored/work" add .gitignore
git -C "$tmp/ignored/work" commit -qm 'ignore source maps'
git -C "$tmp/ignored/work" push -q origin master
make_dist "$tmp/ignored-dist" 'v3'
printf '{"version":3,"mappings":""}\n' > "$tmp/ignored-dist/_astro/app.js.map"
before_ignored=$(origin_head "$tmp/ignored")
TOOL_SLUG=alpha SOURCE_DIR="$tmp/ignored-dist" SITE_DIR="$tmp/ignored/work" \
  bash "$tmp/publish.sh" >/dev/null
after_ignored=$(origin_head "$tmp/ignored")
test "$after_ignored" != "$before_ignored"
git clone -q "$tmp/ignored/origin.git" "$tmp/ignored/verify"
test -f "$tmp/ignored/verify/alpha/docs/_astro/app.js.map"
grep -qx '{"version":3,"mappings":""}' "$tmp/ignored/verify/alpha/docs/_astro/app.js.map"
test ! -e "$tmp/ignored/verify/alpha/docs/_astro/style.oldhash.css"
test ! -e "$tmp/ignored/verify/alpha/docs/pagefind/pagefind-ui.js"
ignored_changed=$(git -C "$tmp/ignored/verify" diff --name-only "$before_ignored" "$after_ignored")
while IFS= read -r path; do
  case "$path" in
    alpha/docs/*) ;;
    *)
      echo "ignored-file publish modified path outside alpha/docs/: $path" >&2
      exit 1
      ;;
  esac
done <<< "$ignored_changed"

# 11. Mutation check: removing --delete must leave stale assets behind.
seed_site_repo "$tmp/mutation"
sed 's/--delete //' "$tmp/publish.sh" > "$tmp/mutated-publish.sh"
TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" SITE_DIR="$tmp/mutation/work" \
  bash "$tmp/mutated-publish.sh" >/dev/null
if [ ! -e "$tmp/mutation/work/alpha/docs/pagefind/pagefind-ui.js" ]; then
  echo 'mutation check failed: removing --delete still deleted stale Pagefind asset' >&2
  exit 1
fi

echo 'docs-publish subtree replacement cases passed; scripts extracted from workflow'
