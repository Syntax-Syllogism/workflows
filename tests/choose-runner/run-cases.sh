#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
workflow="$root/.github/workflows/choose-runner.yml"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Pull the actual gate script from the reusable workflow, preserving its logic.
awk '
  /name: Verify runner eligibility/ { found=1 }
  found && /run: \|/ { inrun=1; next }
  inrun && /^      - name:/ { exit }
  inrun && /^          / { sub(/^          /, ""); print }
' "$workflow" > "$tmp/gate.sh"
test -s "$tmp/gate.sh"
awk '
  /name: Check for an idle self-hosted runner/ { found=1 }
  found && /run: \|/ { inrun=1; next }
  inrun && /^      - name:/ { exit }
  inrun && /^          / { sub(/^          /, ""); print }
' "$workflow" > "$tmp/check.sh"
test -s "$tmp/check.sh"
mkdir "$tmp/bin"
cat > "$tmp/bin/curl" <<'CURL'
#!/usr/bin/env bash
out=
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then out=$2; shift 2; else shift; fi
done
cp "$RUNNER_JSON" "$out"
printf 'called\n' >> "$CURL_CALLS"
printf '%s' "$HTTP_CODE"
CURL
chmod +x "$tmp/bin/curl"

run_gate() {
  local event=$1 visibility=$2 repo=$3 base=$4 head=$5 fork=$6 expected=$7
  : > "$tmp/output"; : > "$tmp/summary"
  EVENT_NAME=$event VISIBILITY=$visibility REPOSITORY=$repo \
    BASE_REPOSITORY=$base HEAD_REPOSITORY=$head IS_FORK=$fork \
    GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" \
    bash "$tmp/gate.sh" >/dev/null
  if [ "$expected" = eligible ]; then
    grep -qx 'eligible=true' "$tmp/output"
    ! grep -q 'runs-on=' "$tmp/output"
  else
    grep -qx 'eligible=false' "$tmp/output"
    grep -qx 'runs-on="ubuntu-latest"' "$tmp/output"
    grep -qx 'self-hosted=false' "$tmp/output"
    grep -qx 'windows-runs-on="windows-latest"' "$tmp/output"
    grep -qx 'windows-self-hosted=false' "$tmp/output"
  fi
}

run_check() {
  local enabled=$1 token=$2 code=$3 json=$4 expected=$5 fallback=${6:-ubuntu-latest}
  local win_expected=${7:-'"windows-latest"'} win_fallback=${8:-windows-latest}
  printf '%s\n' "$json" > "$tmp/fixture.json"
  : > "$tmp/check-output"; : > "$tmp/check-summary"
  ENABLED=$enabled GH_TOKEN=$token HTTP_CODE=$code RUNNER_JSON="$tmp/fixture.json" \
    OWNER=acme LABELS='["self-hosted","ss-local"]' FALLBACK=$fallback MIN_IDLE=1 \
    WINDOWS_LABELS='["self-hosted","ss-win"]' WINDOWS_FALLBACK=$win_fallback WINDOWS_MIN_IDLE=1 \
    RUNNER_TEMP="$tmp" GITHUB_OUTPUT="$tmp/check-output" \
    GITHUB_STEP_SUMMARY="$tmp/check-summary" CURL_CALLS="$tmp/curl-calls" PATH="$tmp/bin:$PATH" \
    bash "$tmp/check.sh" >/dev/null
  grep -Fqx "runs-on=$expected" "$tmp/check-output"
  if [[ $expected == \[* ]]; then
    grep -qx 'self-hosted=true' "$tmp/check-output"
  else
    grep -qx 'self-hosted=false' "$tmp/check-output"
  fi
  grep -Fqx "windows-runs-on=$win_expected" "$tmp/check-output"
  if [[ $win_expected == \[* ]]; then
    grep -qx 'windows-self-hosted=true' "$tmp/check-output"
  else
    grep -qx 'windows-self-hosted=false' "$tmp/check-output"
  fi
}

# Model the workflow's actual step condition: the token-bearing availability
# step runs only when the extracted gate emits eligible=true.
run_workflow_case() {
  local event=$1 visibility=$2 repo=$3 base=$4 head=$5 fork=$6 token=$7 fallback=$8 expected=$9
  : > "$tmp/output"; : > "$tmp/summary"; : > "$tmp/curl-calls"
  EVENT_NAME=$event VISIBILITY=$visibility REPOSITORY=$repo \
    BASE_REPOSITORY=$base HEAD_REPOSITORY=$head IS_FORK=$fork \
    GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" \
    bash "$tmp/gate.sh" >/dev/null
  if grep -qx 'eligible=true' "$tmp/output"; then
    run_check true "$token" 200 \
      '{"runners":[{"status":"online","busy":true,"labels":[{"name":"self-hosted"},{"name":"ss-local"}]}]}' \
      "$expected" "$fallback"
  fi
  if [ "$event" = pull_request ] && [ "$fork" = true ]; then
    grep -qx 'runs-on="ubuntu-latest"' "$tmp/output"
    grep -qx 'self-hosted=false' "$tmp/output"
    grep -qx 'windows-runs-on="windows-latest"' "$tmp/output"
    grep -qx 'windows-self-hosted=false' "$tmp/output"
    test ! -s "$tmp/curl-calls"
  fi
}

run_gate pull_request private acme/repo acme/repo acme/repo false eligible
run_gate push private acme/repo '' '' '' eligible
run_gate workflow_dispatch private acme/repo '' '' '' eligible
run_gate push private '' '' '' '' hosted
run_gate workflow_dispatch private '' '' '' '' hosted
run_gate pull_request private acme/repo acme/repo outsider/repo true hosted
run_gate pull_request private acme/repo acme/repo outsider/repo false hosted
run_gate pull_request private acme/repo acme/repo '' false hosted
run_gate pull_request private acme/repo '' acme/repo false hosted
run_gate pull_request private '' acme/repo acme/repo false hosted
run_gate pull_request unknown acme/repo acme/repo acme/repo false hosted
run_gate pull_request public acme/repo acme/repo acme/repo false hosted
run_gate pull_request_target private acme/repo acme/repo acme/repo false hosted
run_gate push public acme/repo '' '' '' hosted
run_gate schedule private acme/repo '' '' '' hosted
run_check true token 200 '{"runners":[{"status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"ss-local"}]}]}' '["self-hosted","ss-local"]' ubuntu-latest '"windows-latest"'
run_check true token 200 '{"runners":[{"status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"ss-win"}]}]}' '"ubuntu-latest"' ubuntu-latest '["self-hosted","ss-win"]'
run_check true token 200 '{"runners":[{"status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"ss-local"}]},{"status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"ss-win"}]}]}' '["self-hosted","ss-local"]' ubuntu-latest '["self-hosted","ss-win"]'
run_check true token 200 '{"runners":[{"status":"online","busy":true,"labels":[{"name":"self-hosted"},{"name":"ss-local"}]}]}' '"ubuntu-latest"' ubuntu-latest '"windows-latest"'
run_check false token 200 '{"runners":[]}' '"ubuntu-latest"' ubuntu-latest '"windows-latest"'
run_check true '' 200 '{"runners":[]}' '"ubuntu-latest"' ubuntu-latest '"windows-latest"'
run_check true token 500 '{"message":"failure"}' '"ubuntu-latest"' ubuntu-latest '"windows-latest"'
run_check true token 200 '{"runners":[]}' '"custom-hosted"' 'custom-hosted' '"custom-win"' 'custom-win'

# An ineligible fork with a token and hostile fallback/label overrides must
# retain fixed hosted outputs and never enter the mocked API step.
run_workflow_case pull_request private acme/repo acme/repo outsider/repo true token \
  '["attacker-runner"]' 'ubuntu-latest'
test ! -s "$tmp/curl-calls"

for event in push workflow_dispatch; do
  run_workflow_case "$event" private '' '' '' '' token '"hostile-fallback"' 'ubuntu-latest'
  grep -qx 'eligible=false' "$tmp/output"
  grep -qx 'runs-on="ubuntu-latest"' "$tmp/output"
  test ! -s "$tmp/curl-calls"
done

# Mutation check: allowing public visibility must be caught by the public PR case.
sed 's/\[ "$VISIBILITY" = private \]/[ "$VISIBILITY" = private ] || [ "$VISIBILITY" = public ]/' \
  "$tmp/gate.sh" > "$tmp/mutated-gate.sh"
: > "$tmp/output"; : > "$tmp/summary"
EVENT_NAME=pull_request VISIBILITY=public REPOSITORY=acme/repo \
  BASE_REPOSITORY=acme/repo HEAD_REPOSITORY=acme/repo IS_FORK=false \
  GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" \
  bash "$tmp/mutated-gate.sh" >/dev/null
if grep -qx 'eligible=false' "$tmp/output"; then
  echo 'mutation check failed: public visibility bypass was not detected' >&2
  exit 1
fi

# Structural guards: only the hosted gate receives event data; only the gated
# availability check receives the secret; checker and ineligible output stay fixed.
grep -q '^    runs-on: ubuntu-slim$' "$workflow"
! grep -q 'inputs.check_runs_on' "$workflow"
grep -q "if: steps.gate.outputs.eligible == 'true'" "$workflow"
if awk '/id: gate/,/id: check/' "$workflow" | grep -q 'RUNNER_CHECK_TOKEN\|GH_TOKEN'; then
  echo 'gate step must not reference the runner token' >&2
  exit 1
fi
grep -q "echo 'runs-on=\"ubuntu-latest\"'" "$workflow"
grep -q 'github.event.pull_request.head.repo.full_name' "$workflow"
grep -q 'github.event.pull_request.head.repo.fork' "$workflow"
echo 'choose-runner decision and availability cases passed; scripts extracted from workflow'
