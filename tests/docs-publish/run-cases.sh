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

if grep -Eq 'git[[:space:]].*push.*(--force|-f([[:space:]]|$)|force-with-lease)' "$workflow"; then
  echo 'docs-publish.yml must never force-push to site_repo' >&2
  exit 1
fi

# 12. Two publishers starting from the same shallow tip updating disjoint
# products (alpha and beta): second hits non-fast-forward, retries, preserves
# alpha's newer commit and bytes, and lands beta's commit cleanly.
seed_site_repo "$tmp/race-disjoint"
seed_sha=$(origin_head "$tmp/race-disjoint")
git clone -q --depth=1 "file://$tmp/race-disjoint/origin.git" "$tmp/race-disjoint/pub-alpha"
git clone -q --depth=1 "file://$tmp/race-disjoint/origin.git" "$tmp/race-disjoint/pub-beta"
git clone -q "$tmp/race-disjoint/origin.git" "$tmp/race-disjoint/before"

make_dist "$tmp/race-alpha-dist" 'alpha-concurrent-v2'
make_dist "$tmp/race-beta-dist" 'beta-concurrent-v2'
printf '<html>beta docs v2</html>\n' > "$tmp/race-beta-dist/index.html"

TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-alpha-dist" SITE_DIR="$tmp/race-disjoint/pub-alpha" \
  SOURCE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  bash "$tmp/publish.sh" >/dev/null
alpha_sha=$(origin_head "$tmp/race-disjoint")
test "$alpha_sha" != "$seed_sha"

TOOL_SLUG=beta SOURCE_DIR="$tmp/race-beta-dist" SITE_DIR="$tmp/race-disjoint/pub-beta" \
  SOURCE_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-disjoint.stderr"
final_sha=$(origin_head "$tmp/race-disjoint")
test "$final_sha" != "$alpha_sha"

git clone -q "$tmp/race-disjoint/origin.git" "$tmp/race-disjoint/verify"
git -C "$tmp/race-disjoint/verify" merge-base --is-ancestor "$seed_sha" "$alpha_sha"
git -C "$tmp/race-disjoint/verify" merge-base --is-ancestor "$alpha_sha" "$final_sha"

# Second publisher must only modify beta/docs/* on top of alpha_sha.
beta_changed=$(git -C "$tmp/race-disjoint/verify" diff --name-only "$alpha_sha" "$final_sha")
test -n "$beta_changed"
while IFS= read -r path; do
  case "$path" in
    beta/docs/*) ;;
    *)
      echo "disjoint retry modified path outside beta/docs/: $path" >&2
      exit 1
      ;;
  esac
done <<< "$beta_changed"

# Both newer product subtrees and all untouched landing pages are preserved.
grep -qx '<html>alpha docs alpha-concurrent-v2</html>' "$tmp/race-disjoint/verify/alpha/docs/index.html"
grep -qx 'new fragment alpha-concurrent-v2' "$tmp/race-disjoint/verify/alpha/docs/pagefind/fragment/en_new.pf_fragment"
test ! -e "$tmp/race-disjoint/verify/alpha/docs/_astro/style.oldhash.css"
grep -qx '<html>beta docs v2</html>' "$tmp/race-disjoint/verify/beta/docs/index.html"
grep -qx 'new fragment beta-concurrent-v2' "$tmp/race-disjoint/verify/beta/docs/pagefind/fragment/en_new.pf_fragment"
test ! -e "$tmp/race-disjoint/verify/beta/docs/_astro/beta.hash.css"
cmp "$tmp/race-disjoint/before/index.html" "$tmp/race-disjoint/verify/index.html"
cmp "$tmp/race-disjoint/before/alpha/index.html" "$tmp/race-disjoint/verify/alpha/index.html"
cmp "$tmp/race-disjoint/before/alpha/hero.png" "$tmp/race-disjoint/verify/alpha/hero.png"
cmp "$tmp/race-disjoint/before/beta/index.html" "$tmp/race-disjoint/verify/beta/index.html"
grep -q 'Push attempt 1/5' "$tmp/race-disjoint.stderr"

# 13. Overlapping subtree change: two publishers starting from the same shallow
# tip both updating alpha/docs (even different files) must fail safely for the
# second publisher without overwriting the first commit.
seed_site_repo "$tmp/race-overlap"
git clone -q --depth=1 "file://$tmp/race-overlap/origin.git" "$tmp/race-overlap/pub-1"
git clone -q --depth=1 "file://$tmp/race-overlap/origin.git" "$tmp/race-overlap/pub-2"

make_dist "$tmp/race-overlap-dist-1" 'overlap-1'
printf 'from publisher 1\n' > "$tmp/race-overlap-dist-1/from-pub1.txt"
make_dist "$tmp/race-overlap-dist-2" 'overlap-2'
printf 'from publisher 2\n' > "$tmp/race-overlap-dist-2/from-pub2.txt"

TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-overlap-dist-1" SITE_DIR="$tmp/race-overlap/pub-1" \
  bash "$tmp/publish.sh" >/dev/null
overlap_first_sha=$(origin_head "$tmp/race-overlap")

if TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-overlap-dist-2" SITE_DIR="$tmp/race-overlap/pub-2" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-overlap.stderr"; then
  echo 'publish.sh unexpectedly overwrote concurrent alpha/docs commit' >&2
  exit 1
fi
test "$(origin_head "$tmp/race-overlap")" = "$overlap_first_sha"
grep -q 'changed alpha/docs' "$tmp/race-overlap.stderr"
git clone -q "$tmp/race-overlap/origin.git" "$tmp/race-overlap/verify"
test -f "$tmp/race-overlap/verify/alpha/docs/from-pub1.txt"
test ! -e "$tmp/race-overlap/verify/alpha/docs/from-pub2.txt"

# 14. Concurrent sibling landing page edit (alpha/index.html) is disjoint from
# alpha/docs and is preserved on retry.
seed_site_repo "$tmp/race-landing"
git clone -q --depth=1 "file://$tmp/race-landing/origin.git" "$tmp/race-landing/pub-alpha"
printf '<html>alpha landing updated</html>\n' > "$tmp/race-landing/work/alpha/index.html"
git -C "$tmp/race-landing/work" add alpha/index.html
git -C "$tmp/race-landing/work" commit -qm 'update alpha landing'
git -C "$tmp/race-landing/work" push -q origin master
landing_sha=$(origin_head "$tmp/race-landing")

TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-alpha-dist" SITE_DIR="$tmp/race-landing/pub-alpha" \
  bash "$tmp/publish.sh" >/dev/null 2>/dev/null
landing_final_sha=$(origin_head "$tmp/race-landing")
test "$landing_final_sha" != "$landing_sha"
git clone -q "$tmp/race-landing/origin.git" "$tmp/race-landing/verify"
git -C "$tmp/race-landing/verify" merge-base --is-ancestor "$landing_sha" "$landing_final_sha"
grep -qx '<html>alpha landing updated</html>' "$tmp/race-landing/verify/alpha/index.html"
grep -qx '<html>alpha docs alpha-concurrent-v2</html>' "$tmp/race-landing/verify/alpha/docs/index.html"

# 15. Concurrent commit creating a new product parent as a symlink (gamma -> beta)
# is caught after resetting on retry without modifying beta/docs.
seed_site_repo "$tmp/race-symlink"
git clone -q --depth=1 "file://$tmp/race-symlink/origin.git" "$tmp/race-symlink/pub-gamma"
ln -s beta "$tmp/race-symlink/work/gamma"
git -C "$tmp/race-symlink/work" add gamma
git -C "$tmp/race-symlink/work" commit -qm 'add gamma symlink'
git -C "$tmp/race-symlink/work" push -q origin master
symlink_race_sha=$(origin_head "$tmp/race-symlink")

if TOOL_SLUG=gamma SOURCE_DIR="$tmp/gamma-dist" SITE_DIR="$tmp/race-symlink/pub-gamma" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-symlink.stderr"; then
  echo 'publish.sh unexpectedly followed concurrent symlinked parent on retry' >&2
  exit 1
fi
test "$(origin_head "$tmp/race-symlink")" = "$symlink_race_sha"
grep -q 'Target parent path must be a real directory: gamma' "$tmp/race-symlink.stderr"
git clone -q "$tmp/race-symlink/origin.git" "$tmp/race-symlink/verify"
grep -qx '<html>beta docs</html>' "$tmp/race-symlink/verify/beta/docs/index.html"

# 16. Non-race push failure (origin/master did not advance) aborts after 1 attempt.
seed_site_repo "$tmp/push-fail"
real_git=$(command -v git)
fail_bin="$tmp/fail-git-bin"
fail_count="$tmp/fail-push-count"
mkdir -p "$fail_bin"
: > "$fail_count"
cat > "$fail_bin/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = push ]; then
    echo x >> "$fail_count"
    echo 'remote: Permission denied' >&2
    exit 128
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$fail_bin/git"
before_fail=$(origin_head "$tmp/push-fail")
if PATH="$fail_bin:$PATH" TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" \
  SITE_DIR="$tmp/push-fail/work" bash "$tmp/publish.sh" >/dev/null 2>"$tmp/push-fail.stderr"; then
  echo 'publish.sh unexpectedly succeeded on non-race push failure' >&2
  exit 1
fi
test "$(wc -l < "$fail_count" | tr -d ' ')" = '1'
test "$(origin_head "$tmp/push-fail")" = "$before_fail"
grep -q 'did not advance' "$tmp/push-fail.stderr"

# 17. Diverged or rewritten origin/master fails safely without resetting or force-pushing.
seed_site_repo "$tmp/race-diverged"
git clone -q --depth=1 "file://$tmp/race-diverged/origin.git" "$tmp/race-diverged/pub-alpha"
git init -q -b master "$tmp/race-diverged/unrelated"
git -C "$tmp/race-diverged/unrelated" config user.name 'test-user'
git -C "$tmp/race-diverged/unrelated" config user.email 'test@example.com'
printf '<html>rewritten</html>\n' > "$tmp/race-diverged/unrelated/index.html"
git -C "$tmp/race-diverged/unrelated" add index.html
git -C "$tmp/race-diverged/unrelated" commit -qm 'unrelated root'
git -C "$tmp/race-diverged/unrelated" remote add origin "file://$tmp/race-diverged/origin.git"
git -C "$tmp/race-diverged/unrelated" push -q --force origin master
unrelated_sha=$(origin_head "$tmp/race-diverged")

if TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" SITE_DIR="$tmp/race-diverged/pub-alpha" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-diverged.stderr"; then
  echo 'publish.sh unexpectedly retried across diverged/rewritten origin/master' >&2
  exit 1
fi
test "$(origin_head "$tmp/race-diverged")" = "$unrelated_sha"
grep -q 'diverged or was rewritten' "$tmp/race-diverged.stderr"

# 18. Retry exhaustion fails cleanly after 5 attempts when origin keeps advancing
# with disjoint commits, preserving all concurrent commits.
seed_site_repo "$tmp/race-exhaust"
git clone -q --depth=1 "file://$tmp/race-exhaust/origin.git" "$tmp/race-exhaust/pub-alpha"
exhaust_bin="$tmp/exhaust-git-bin"
exhaust_count="$tmp/exhaust-push-count"
mkdir -p "$exhaust_bin"
: > "$exhaust_count"
cat > "$exhaust_bin/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = push ] && [ "\${EXHAUST_HOOK_ACTIVE:-1}" = 1 ]; then
    n=\$(( \$(wc -l < "$exhaust_count") + 1 ))
    echo "\$n" >> "$exhaust_count"
    EXHAUST_HOOK_ACTIVE=0 bash -c '
      printf "bump %s\n" "\$1" > "\$2/beta/docs/bump-\$1.txt"
      "\$3" -C "\$2" add -- "beta/docs/bump-\$1.txt"
      "\$3" -C "\$2" commit -qm "concurrent bump \$1"
      "\$3" -C "\$2" push -q origin master
    ' _ "\$n" "$tmp/race-exhaust/work" "$real_git"
    break
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$exhaust_bin/git"

if PATH="$exhaust_bin:$PATH" TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" \
  SITE_DIR="$tmp/race-exhaust/pub-alpha" bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-exhaust.stderr"; then
  echo 'publish.sh unexpectedly succeeded despite continuous concurrent pushes' >&2
  exit 1
fi
test "$(wc -l < "$exhaust_count" | tr -d ' ')" = '5'
grep -q 'after 5 attempts' "$tmp/race-exhaust.stderr"
git clone -q "$tmp/race-exhaust/origin.git" "$tmp/race-exhaust/verify"
for n in 1 2 3 4 5; do
  test -f "$tmp/race-exhaust/verify/beta/docs/bump-${n}.txt"
done
grep -qx '<html>alpha old docs</html>' "$tmp/race-exhaust/verify/alpha/docs/index.html"

# 19. Merge commit that keeps a side branch's older alpha/docs tree (where the
# side commit only edited a landing page and the merge is TREESAME to the side
# parent on alpha/docs) must be caught by the direct subtree diff check without
# relying on path-limited git log merge-simplification behavior.
seed_site_repo "$tmp/race-merge-older"
git -C "$tmp/race-merge-older/work" checkout -qb side
printf '<html>root from side</html>\n' > "$tmp/race-merge-older/work/index.html"
git -C "$tmp/race-merge-older/work" add index.html
git -C "$tmp/race-merge-older/work" commit -qm 'side landing edit'

git -C "$tmp/race-merge-older/work" checkout -q master
printf '<html>alpha v2 docs</html>\n' > "$tmp/race-merge-older/work/alpha/docs/index.html"
git -C "$tmp/race-merge-older/work" add alpha/docs/index.html
git -C "$tmp/race-merge-older/work" commit -qm 'update alpha docs to v2'
git -C "$tmp/race-merge-older/work" push -q origin master
merge_base_sha=$(origin_head "$tmp/race-merge-older")

# Clone the shallow publisher checkout at merge_base_sha (alpha docs v2).
git clone -q --depth=1 "file://$tmp/race-merge-older/origin.git" "$tmp/race-merge-older/pub-alpha"

# Merge side onto master, deliberately selecting side's older alpha/docs tree.
git -C "$tmp/race-merge-older/work" merge -q --no-commit --no-ff side
git -C "$tmp/race-merge-older/work" checkout -q side -- alpha/docs
git -C "$tmp/race-merge-older/work" commit -qm 'merge side keeping side alpha/docs'
git -C "$tmp/race-merge-older/work" push -q origin master
merge_tip_sha=$(origin_head "$tmp/race-merge-older")

# Confirm git diff --quiet detects the subtree change relative to merge_base_sha.
if git -C "$tmp/race-merge-older/work" diff --quiet "$merge_base_sha" "$merge_tip_sha" -- alpha/docs; then
  echo 'expected git diff --quiet to detect merge reverting alpha/docs' >&2
  exit 1
fi

make_dist "$tmp/race-merge-older-dist" 'v3-should-abort'
if TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-merge-older-dist" SITE_DIR="$tmp/race-merge-older/pub-alpha" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-merge-older.stderr"; then
  echo 'publish.sh unexpectedly overwrote merge-selected alpha/docs tree' >&2
  exit 1
fi
test "$(origin_head "$tmp/race-merge-older")" = "$merge_tip_sha"
grep -q 'changed alpha/docs' "$tmp/race-merge-older.stderr"
git clone -q "$tmp/race-merge-older/origin.git" "$tmp/race-merge-older/verify"
grep -qx '<html>alpha old docs</html>' "$tmp/race-merge-older/verify/alpha/docs/index.html"
grep -qx '<html>root from side</html>' "$tmp/race-merge-older/verify/index.html"

# 20. Intermediate commit modifying alpha/docs that is later reverted (so the
# net subtree diff is empty) is still caught by the full-history check.
seed_site_repo "$tmp/race-reverted"
reverted_base_sha=$(origin_head "$tmp/race-reverted")
git clone -q --depth=1 "file://$tmp/race-reverted/origin.git" "$tmp/race-reverted/pub-alpha"

printf '<html>alpha transient docs</html>\n' > "$tmp/race-reverted/work/alpha/docs/index.html"
git -C "$tmp/race-reverted/work" add alpha/docs/index.html
git -C "$tmp/race-reverted/work" commit -qm 'transient alpha/docs edit'
git -C "$tmp/race-reverted/work" revert --no-edit HEAD >/dev/null
git -C "$tmp/race-reverted/work" push -q origin master
reverted_tip_sha=$(origin_head "$tmp/race-reverted")

git -C "$tmp/race-reverted/work" diff --quiet "$reverted_base_sha" "$reverted_tip_sha" -- alpha/docs
test -n "$(git -C "$tmp/race-reverted/work" log -n 1 --full-history --format=%H "${reverted_base_sha}..${reverted_tip_sha}" -- alpha/docs)"

if TOOL_SLUG=alpha SOURCE_DIR="$tmp/update-dist" SITE_DIR="$tmp/race-reverted/pub-alpha" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-reverted.stderr"; then
  echo 'publish.sh unexpectedly ignored intermediate alpha/docs commit that was reverted' >&2
  exit 1
fi
test "$(origin_head "$tmp/race-reverted")" = "$reverted_tip_sha"
grep -q 'modified alpha/docs' "$tmp/race-reverted.stderr"

# 21. Shallow publisher retrying after a disjoint merge from a branch forked
# before its base commit: unshallows on retry, does not falsely trip on pre-base
# alpha/docs history reached through the merge's second parent, preserves the
# disjoint merge's beta/docs change, and lands the new alpha/docs content.
seed_site_repo "$tmp/race-shallow-merge"
printf '<html>alpha pre-base docs</html>\n' > "$tmp/race-shallow-merge/work/alpha/docs/page.html"
git -C "$tmp/race-shallow-merge/work" add alpha/docs/page.html
git -C "$tmp/race-shallow-merge/work" commit -qm 'early pre-base alpha docs edit'

git -C "$tmp/race-shallow-merge/work" checkout -qb side-prebase
printf '<html>beta from pre-base side</html>\n' > "$tmp/race-shallow-merge/work/beta/docs/page.html"
git -C "$tmp/race-shallow-merge/work" add beta/docs/page.html
git -C "$tmp/race-shallow-merge/work" commit -qm 'side beta docs edit'

git -C "$tmp/race-shallow-merge/work" checkout -q master
printf '<html>alpha base docs</html>\n' > "$tmp/race-shallow-merge/work/alpha/docs/page.html"
git -C "$tmp/race-shallow-merge/work" add alpha/docs/page.html
git -C "$tmp/race-shallow-merge/work" commit -qm 'advance master alpha base'
git -C "$tmp/race-shallow-merge/work" push -q origin master
shallow_merge_base_sha=$(origin_head "$tmp/race-shallow-merge")

git clone -q --depth=1 "file://$tmp/race-shallow-merge/origin.git" "$tmp/race-shallow-merge/pub-alpha"
test "$(git -C "$tmp/race-shallow-merge/pub-alpha" rev-parse --is-shallow-repository)" = true

git -C "$tmp/race-shallow-merge/work" merge -q --no-ff -m 'merge pre-base side branch' side-prebase
git -C "$tmp/race-shallow-merge/work" push -q origin master
shallow_merge_tip_sha=$(origin_head "$tmp/race-shallow-merge")

git -C "$tmp/race-shallow-merge/work" diff --quiet "$shallow_merge_base_sha" "$shallow_merge_tip_sha" -- alpha/docs

make_dist "$tmp/race-shallow-merge-dist" 'after-disjoint-merge'
printf '<html>alpha published after disjoint merge</html>\n' > "$tmp/race-shallow-merge-dist/page.html"

TOOL_SLUG=alpha SOURCE_DIR="$tmp/race-shallow-merge-dist" SITE_DIR="$tmp/race-shallow-merge/pub-alpha" \
  bash "$tmp/publish.sh" >/dev/null 2>"$tmp/race-shallow-merge.stderr"
shallow_merge_final_sha=$(origin_head "$tmp/race-shallow-merge")
test "$shallow_merge_final_sha" != "$shallow_merge_tip_sha"
test "$(git -C "$tmp/race-shallow-merge/pub-alpha" rev-parse --is-shallow-repository)" = false
grep -q 'Push attempt 1/5' "$tmp/race-shallow-merge.stderr"

git clone -q "$tmp/race-shallow-merge/origin.git" "$tmp/race-shallow-merge/verify"
git -C "$tmp/race-shallow-merge/verify" merge-base --is-ancestor "$shallow_merge_tip_sha" "$shallow_merge_final_sha"
shallow_merge_changed=$(git -C "$tmp/race-shallow-merge/verify" diff --name-only "$shallow_merge_tip_sha" "$shallow_merge_final_sha")
test -n "$shallow_merge_changed"
while IFS= read -r path; do
  case "$path" in
    alpha/docs/*) ;;
    *)
      echo "shallow disjoint merge retry modified path outside alpha/docs/: $path" >&2
      exit 1
      ;;
  esac
done <<< "$shallow_merge_changed"
grep -qx '<html>beta from pre-base side</html>' "$tmp/race-shallow-merge/verify/beta/docs/page.html"
grep -qx '<html>alpha published after disjoint merge</html>' "$tmp/race-shallow-merge/verify/alpha/docs/page.html"

echo 'docs-publish subtree replacement cases passed; scripts extracted from workflow'
