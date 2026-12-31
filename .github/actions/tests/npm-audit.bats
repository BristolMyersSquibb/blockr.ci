#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../npm-audit/npm-audit.sh"
  cd "$BATS_TEST_TMPDIR"
  export STUB="$BATS_TEST_TMPDIR/stub"
  export GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export GITHUB_WORKSPACE="$BATS_TEST_TMPDIR"
  export GITHUB_REPOSITORY=acme/alpha
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
  export ISSUES_REPO=acme/ci
  export BASE=base-sha
  export NOW=2026-12-01T00:00:00Z
  mkdir -p "$STUB/audit" "$STUB/advisories" "$STUB/times" bin pkg
  : > "$GH_LOG"
  echo '[]' > "$STUB/issues.json"

  # A gh that records its arguments, and answers a download with the file
  # in $STUB/contents/<repo>/<ref>/<path>, the issues with
  # $STUB/issues.json, and an advisory with $STUB/advisories/<id>.json.
  # A file that is missing fails, as gh fails on a 404.
  cat > bin/gh <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
filter=.
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    repos/*/contents/*)
      rest=${1#repos/}
      repo=${rest%%/contents/*}
      rest=${rest#*/contents/}
      file="$STUB/contents/$repo/${rest##*\?ref=}/${rest%%\?ref=*}" ;;
    repos/*/issues\?*) file="$STUB/issues.json" ;;
    advisories/*) file="$STUB/advisories/${1#advisories/}.json" ;;
  esac
  shift
done
[ -f "${file:-}" ] || { echo '{ "message": "Not Found" }'; exit 1; }
jq -r "$filter" "$file"
STUB

  # An npm that answers an audit with the report in $STUB/audit/<name>.json,
  # where <name> is the name in the lockfile, and npm view with the
  # publish times in $STUB/times/<package>.json.
  cat > bin/npm <<'STUB'
#!/usr/bin/env bash
if [ "$1" = view ]; then
  exec cat "$STUB/times/$2.json"
fi
while [ "$#" -gt 0 ]; do
  [ "$1" = --prefix ] && prefix=$2
  shift
done
cat "$STUB/audit/$(jq -r .name "$prefix/package-lock.json").json"
STUB
  chmod +x bin/gh bin/npm
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  lockfile head pkg/package-lock.json
  lockfile base "$STUB/contents/acme/alpha/base-sha/pkg/package-lock.json"
  report head
  report base
  echo 'min-release-age=7' > pkg/.npmrc
  echo '{"7.0.6": "2024-11-18T14:21:34.889Z", "7.1.0": "2026-11-28T18:48:48.179Z", "6.0.7": "2026-11-28T18:50:01.841Z"}' \
    > "$STUB/times/cross-spawn.json"
  cd pkg
}

# Writes the lockfile NAME to FILE, with cross-spawn 7.0.6 and debug 4.4.2.
lockfile() {
  mkdir -p "$(dirname "$2")"
  jq -n --arg name "$1" '{name: $name, lockfileVersion: 3, packages: {"": {name: $name},
    "node_modules/cross-spawn": {version: "7.0.6"}, "node_modules/debug": {version: "4.4.2"}}}' > "$2"
}

# Writes the report of npm audit for the lockfile NAME, with an advisory
# for each argument after it, as "<package> <id> <severity> <range> [<cwe>]".
report() {
  local name=$1
  shift
  jq -n '{vulnerabilities: (reduce ($ARGS.positional[] | split(" ")) as [$package, $id, $severity, $range, $cwe] ({};
    .[$package] = {name: $package, nodes: ["node_modules/\($package)"],
      via: ((.[$package].via // []) + [{url: "https://github.com/advisories/\($id)",
        title: "Title of \($id)", $severity, $range, cwe: [$cwe // empty]}])}))}' \
    --args "$@" > "$STUB/audit/$name.json"
}

# Writes an advisory of cross-spawn to the advisory database, with a
# "<range>|<first patched version>" for each argument after its id.
advisory() {
  local id=$1
  shift
  jq -n '{vulnerabilities: [$ARGS.positional[] | split("|") |
    {package: {ecosystem: "npm", name: "cross-spawn"},
     vulnerable_version_range: .[0], first_patched_version: .[1]}]}' \
    --args "$@" > "$STUB/advisories/$id.json"
}

ADVISORY="The advisory GHSA-aaaa-aaaa-aaaa, rated high, affects cross-spawn <7.1.0, and the lockfile holds 7.0.6: https://github.com/advisories/GHSA-aaaa-aaaa-aaaa."

@test "a lockfile without advisories passes, without a call to GitHub" {
  run bash "$SCRIPT"
  assert_success
  assert_output ""
  [ ! -s "$GH_LOG" ]
}

@test "a compromised release stops the step, whatever its severity" {
  report head "debug GHSA-4x49-vf9v-38px low =4.4.2 CWE-506"

  run bash "$SCRIPT"
  assert_failure
  assert_output "::error::The advisory GHSA-4x49-vf9v-38px, rated low, affects debug =4.4.2, and the lockfile holds 4.4.2: https://github.com/advisories/GHSA-4x49-vf9v-38px. It marks a compromised release, so the job stops before npm ci installs it."
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "an advisory that the base branch lacks fails the job, after npm ci" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"

  run bash "$SCRIPT"
  assert_success
  assert_output "::error::$ADVISORY The lockfile of the base branch holds no version that it affects, so this pull request brings it in. If the base branch took a fix early, take it again, with npm update cross-spawn --min-release-age-exclude=cross-spawn."
  assert_equal "$(cat "$GITHUB_OUTPUT")" "failed=true"

  run grep contents "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/alpha/contents/pkg/package-lock.json?ref=base-sha"
}

@test "a base branch without the lockfile holds no advisory" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  rm "$STUB/contents/acme/alpha/base-sha/pkg/package-lock.json"

  run bash "$SCRIPT"
  assert_success
  assert_line "::warning::Could not audit the lockfile of the base branch, so every advisory counts as one that this pull request brings in."
  assert_line --partial "so this pull request brings it in."
  assert_equal "$(cat "$GITHUB_OUTPUT")" "failed=true"
}

@test "an advisory takes the fix from the range that holds the lockfile's version" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  report base "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  advisory GHSA-aaaa-aaaa-aaaa ">= 6.0.0, < 6.0.7|6.0.7" "< 7.1.0|7.1.0"
  echo '{"6.0.7": "2026-11-20T00:00:00.000Z", "7.1.0": "2026-11-28T18:48:48.179Z"}' \
    > "$STUB/times/cross-spawn.json"

  run bash "$SCRIPT"
  assert_success
  assert_output "::warning::$ADVISORY Its first fixed version, 7.1.0, passes the min-release-age on 2026-12-05 18:49 UTC, and the check fails from then on. To take the fix now, run npm update cross-spawn --min-release-age-exclude=cross-spawn, and commit the lockfile."
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "an advisory that the base branch holds warns until its fix passes the min-release-age" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  report base "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  advisory GHSA-aaaa-aaaa-aaaa ">= 6.0.0, < 6.0.7|6.0.7" "< 7.1.0|7.1.0"

  run bash "$SCRIPT"
  assert_success
  assert_output "::warning::$ADVISORY Its first fixed version, 7.1.0, passes the min-release-age on 2026-12-05 18:49 UTC, and the check fails from then on. To take the fix now, run npm update cross-spawn --min-release-age-exclude=cross-spawn, and commit the lockfile."
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "an advisory that the base branch holds fails once the fix passes the min-release-age" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  report base "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  advisory GHSA-aaaa-aaaa-aaaa "< 7.1.0|7.1.0"
  export NOW=2026-12-05T18:49:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output "::error::$ADVISORY Its first fixed version, 7.1.0, passed the min-release-age on 2026-12-05 18:49 UTC. Run npm update cross-spawn, and commit the lockfile."
  assert_equal "$(cat "$GITHUB_OUTPUT")" "failed=true"
}

@test "outside a pull request, the base branch counts as holding every advisory" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0"
  advisory GHSA-aaaa-aaaa-aaaa "< 7.1.0|7.1.0"
  export BASE=""

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::$ADVISORY Its first fixed version, 7.1.0, passes"
  run grep -c contents "$GH_LOG"
  assert_output 0
}

@test "an advisory that no release fixes, or that cannot be read, fails the job" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0" "cross-spawn GHSA-bbbb-bbbb-bbbb critical <7.1.0"
  report base "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0" "cross-spawn GHSA-bbbb-bbbb-bbbb critical <7.1.0"
  advisory GHSA-aaaa-aaaa-aaaa

  run bash "$SCRIPT"
  assert_success
  assert_line "::error::$ADVISORY No release fixes it. To skip it, close its issue in acme/ci as not planned."
  assert_line --partial "GHSA-bbbb-bbbb-bbbb, rated critical, affects cross-spawn <7.1.0, and the lockfile holds 7.0.6: https://github.com/advisories/GHSA-bbbb-bbbb-bbbb. The check could not read which version fixes it, or when that version was published."
  assert_equal "$(cat "$GITHUB_OUTPUT")" "failed=true"
}

@test "an advisory whose issue is closed as not planned is skipped" {
  report head "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0" "cross-spawn GHSA-bbbb-bbbb-bbbb high <7.1.0"
  report base "cross-spawn GHSA-aaaa-aaaa-aaaa high <7.1.0" "cross-spawn GHSA-bbbb-bbbb-bbbb high <7.1.0"
  advisory GHSA-bbbb-bbbb-bbbb "< 7.1.0|7.1.0"
  echo '[{"number": 7, "title": "Advisory GHSA-aaaa-aaaa-aaaa in `cross-spawn`", "state": "closed", "state_reason": "not_planned"},
    {"number": 8, "title": "Advisory GHSA-bbbb-bbbb-bbbb in `cross-spawn`", "state": "closed", "state_reason": "completed"}]' \
    > "$STUB/issues.json"

  run bash "$SCRIPT"
  assert_success
  assert_line "::notice::$ADVISORY The check skips it, since acme/ci#7 is closed as not planned."
  assert_line --partial "::warning::The advisory GHSA-bbbb-bbbb-bbbb"
  [ ! -s "$GITHUB_OUTPUT" ]
}

@test "a min-release-age-exclude in the .npmrc fails the job" {
  echo 'min-release-age-exclude[]=cross-spawn' >> .npmrc

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::error::The .npmrc sets min-release-age-exclude"
  assert_equal "$(cat "$GITHUB_OUTPUT")" "failed=true"
}

@test "an audit that fails stops the step, with what npm says" {
  echo '{"message": "request to https://registry.npmjs.org failed"}' > "$STUB/audit/head.json"

  run bash "$SCRIPT"
  assert_failure
  assert_line "::error::The audit of the lockfile failed: request to https://registry.npmjs.org failed"
}
