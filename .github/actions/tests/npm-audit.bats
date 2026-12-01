#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../npm-audit/npm-audit.sh"
  cd "$BATS_TEST_TMPDIR"

  export DIRECTORY=.
  export BASE=base0
  export GITHUB_REPOSITORY=acme/widget
  export ISSUES_REPO=acme/ci
  export NOW=2026-12-01T12:00:00Z
  export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
  export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
  export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  export STUB="$BATS_TEST_TMPDIR/stub"
  export GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export NPM_LOG="$BATS_TEST_TMPDIR/npm.log"
  mkdir -p "$RUNNER_TEMP" "$STUB/audit" "$STUB/contents" "$STUB/advisories" \
    "$STUB/times" bin pkg
  : > "$GITHUB_OUTPUT"
  : > "$GITHUB_STEP_SUMMARY"
  : > "$GH_LOG"
  : > "$NPM_LOG"

  # A gh that records its arguments.  It answers a download of a file at
  # a commit with $STUB/contents/<commit>/<path>, a read of an advisory
  # with $STUB/advisories/<id>.json, and the list of issues with
  # $STUB/issues.json, or an empty list.  A file that is missing fails,
  # as gh fails on a 404.
  cat > bin/gh <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
file=""
for arg; do
  case "$arg" in
    repos/*/contents/*)
      rest=${arg#*/contents/}
      file="$STUB/contents/${rest##*\?ref=}/${rest%%\?ref=*}" ;;
    advisories/*)
      file="$STUB/advisories/${arg#advisories/}.json" ;;
    repos/*/issues\?*)
      if [ -n "${GH_ISSUES_FAIL:-}" ]; then
        file=missing
      elif [ -f "$STUB/issues.json" ]; then
        file="$STUB/issues.json"
      else
        echo '[]'
        exit 0
      fi ;;
  esac
done
if [ -f "$file" ]; then
  cat "$file"
else
  echo '{ "message": "Not Found", "status": "404" }'
  echo 'gh: Not Found (HTTP 404)' >&2
  exit 1
fi
STUB

  # An npm that records its arguments.  It answers an audit with the
  # report in $STUB/audit/<name>.json, where <name> is the name in the
  # lockfile that it audits, and exits 1 on any report but the clean one,
  # as npm does on a finding or an error.  It answers npm view <package>
  # time with $STUB/times/<package>.json.
  cat > bin/npm <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NPM_LOG"
if [ "$1" = view ]; then
  file="$STUB/times/$2.json"
  if [ -f "$file" ]; then
    cat "$file"
    exit 0
  fi
  echo '{ "error": { "code": "E404", "summary": "Not Found" } }'
  exit 1
fi
prefix=.
while [ "$#" -gt 0 ]; do
  [ "$1" = --prefix ] && prefix=$2
  shift
done
report=$(jq -r .name "$prefix/package-lock.json")
cat "$STUB/audit/$report.json"
[ "$report" = clean ]
STUB
  chmod +x bin/gh bin/npm
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export PATH

  # The reports, in the shape that npm audit --json prints.  In spawn,
  # cross-spawn has a critical advisory, and ms a moderate one.
  cat > "$STUB/audit/clean.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {},
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 0, "high": 0, "critical": 0, "total": 0 }
  }
}
JSON

  cat > "$STUB/audit/spawn.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {
    "cross-spawn": {
      "name": "cross-spawn",
      "severity": "critical",
      "isDirect": false,
      "via": [
        {
          "source": 1250823,
          "name": "cross-spawn",
          "dependency": "cross-spawn",
          "title": "cross-spawn: Command injection on Windows when spawning batch files",
          "url": "https://github.com/advisories/GHSA-ghv9-86vm-4v8m",
          "severity": "critical",
          "cwe": ["CWE-78"],
          "range": "<6.0.7 || >=7.0.0 <7.1.0"
        }
      ],
      "effects": [],
      "range": "<6.0.7 || 7.0.0 - 7.0.6",
      "nodes": ["node_modules/cross-spawn", "node_modules/old/node_modules/cross-spawn", "node_modules/new/node_modules/cross-spawn"],
      "fixAvailable": true
    },
    "ms": {
      "name": "ms",
      "severity": "moderate",
      "isDirect": false,
      "via": [
        {
          "source": 1,
          "name": "ms",
          "dependency": "ms",
          "title": "A moderate advisory",
          "url": "https://github.com/advisories/GHSA-0000-0000-0000",
          "severity": "moderate",
          "cwe": [],
          "range": "<3.0.0"
        }
      ],
      "effects": [],
      "range": "<3.0.0",
      "nodes": ["node_modules/ms"],
      "fixAvailable": true
    }
  },
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 1, "high": 0, "critical": 1, "total": 2 }
  }
}
JSON

  # The advisory of the compromised debug 4.4.2 is rated high, and carries
  # CWE-506, Embedded Malicious Code.
  cat > "$STUB/audit/malware.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {
    "debug": {
      "name": "debug",
      "severity": "high",
      "isDirect": true,
      "via": [
        {
          "source": 1107615,
          "name": "debug",
          "dependency": "debug",
          "title": "debug@4.4.2 contains malware after npm account takeover",
          "url": "https://github.com/advisories/GHSA-4x49-vf9v-38px",
          "severity": "high",
          "cwe": ["CWE-506"],
          "range": "=4.4.2"
        }
      ],
      "effects": [],
      "range": "4.4.2",
      "nodes": ["node_modules/debug"],
      "fixAvailable": false
    }
  },
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 0, "high": 1, "critical": 0, "total": 1 }
  }
}
JSON

  cat > "$STUB/audit/moderate.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {
    "ms": {
      "name": "ms",
      "severity": "moderate",
      "via": [
        {
          "title": "A moderate advisory",
          "url": "https://github.com/advisories/GHSA-0000-0000-0000",
          "severity": "moderate",
          "cwe": [],
          "range": "<3.0.0"
        }
      ],
      "nodes": ["node_modules/ms"]
    }
  },
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 1, "high": 0, "critical": 0, "total": 1 }
  }
}
JSON

  # What npm prints when it cannot reach the registry.
  cat > "$STUB/audit/error.json" <<'JSON'
{
  "message": "request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed, reason: getaddrinfo EAI_AGAIN registry.npmjs.org",
  "error": { "summary": "", "detail": "" }
}
JSON

  # The advisory of cross-spawn names a first patched version for each
  # range that it affects, as GitHub's advisory database does.
  cat > "$STUB/advisories/GHSA-ghv9-86vm-4v8m.json" <<'JSON'
{
  "ghsa_id": "GHSA-ghv9-86vm-4v8m",
  "severity": "critical",
  "vulnerabilities": [
    {
      "package": { "ecosystem": "npm", "name": "cross-spawn" },
      "vulnerable_version_range": ">= 7.0.0, < 7.1.0",
      "first_patched_version": "7.1.0"
    },
    {
      "package": { "ecosystem": "npm", "name": "cross-spawn" },
      "vulnerable_version_range": "< 6.0.7",
      "first_patched_version": "6.0.7"
    }
  ]
}
JSON

  cat > "$STUB/times/cross-spawn.json" <<'JSON'
{
  "created": "2014-06-30T01:04:42.962Z",
  "modified": "2026-11-29T05:12:21.160Z",
  "6.0.5": "2018-03-02T10:00:00.000Z",
  "6.0.7": "2026-11-30T09:00:00.000Z",
  "7.0.6": "2024-11-18T13:59:52.129Z",
  "7.1.0": "2026-11-28T18:48:48.179Z",
  "7.1.2": "2026-11-29T03:57:00.653Z"
}
JSON

  cd pkg
}

# Writes a lockfile.  Its name selects the report that npm answers its
# audit with.  It holds cross-spawn at VERSION, 7.0.6 by default, and
# OLD and NEW, when set, hold copies of their own.
lockfile() {
  local name=$1 file=${2:-package-lock.json}
  mkdir -p "$(dirname "$file")"
  jq -n --arg name "$name" --arg version "${VERSION:-7.0.6}" \
    --arg old "${OLD:-}" --arg new "${NEW:-}" '{
    name: $name,
    lockfileVersion: 3,
    packages: ({
      "": { name: $name },
      "node_modules/cross-spawn": { version: $version },
      "node_modules/debug": { version: "4.4.2" },
      "node_modules/ms": { version: "2.1.3" }
    } +
    (if $old == "" then {} else {"node_modules/old/node_modules/cross-spawn": { version: $old }} end) +
    (if $new == "" then {} else {"node_modules/new/node_modules/cross-spawn": { version: $new }} end))
  }' > "$file"
}

# Puts a lockfile on the base branch, at a path.
base_lockfile() {
  local name=$1 path=${2:-package-lock.json}
  lockfile "$name" "$STUB/contents/$BASE/$path"
}

# Writes the list of issues: each argument is number:state:reason:id.
issues() {
  local spec
  for spec; do
    IFS=: read -r number state reason id <<< "$spec"
    jq -n --argjson number "$number" --arg state "$state" --arg reason "$reason" \
      --arg id "$id" '{
      number: $number, state: $state,
      state_reason: (if $reason == "" then null else $reason end),
      title: "Advisory \($id) in `cross-spawn`, rated critical",
      body: "<!-- npm-audit: \($id) -->\nThe advisory."
    }'
  done | jq -s . > "$STUB/issues.json"
}

@test "a clean lockfile passes, and reads nothing else" {
  lockfile clean

  run bash "$SCRIPT"
  assert_success

  run cat "$GITHUB_OUTPUT"
  assert_output ""

  run cat "$GH_LOG"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "## Audit of the npm dependencies in package-lock.json"
  assert_line "No version in the lockfile has an advisory of high or critical severity, or one of a compromised release."
}

@test "audits the lockfile, and the one of the base branch on its own" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn

  run bash "$SCRIPT"
  assert_success

  run cat "$NPM_LOG"
  assert_line --index 0 "audit --package-lock-only --json"
  assert_line --index 1 --regexp "^audit --package-lock-only --json --prefix $RUNNER_TEMP/npm-audit\.[A-Za-z0-9]+/base$"

  run grep contents "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/widget/contents/package-lock.json?ref=base0"
}

@test "an advisory that the base branch holds too warns while its fix is younger than the min-release-age" {
  printf '# A comment\nmin-release-age=7\nstrict-allow-scripts=true\n' > .npmrc
  lockfile spawn
  base_lockfile spawn

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The lockfile holds cross-spawn 7.0.6, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects. The first fixed version, 7.1.0, passes the min-release-age of 7 days on 2026-12-05 18:49 UTC. Until then the check warns, and from then on it fails. To take the fix now, run npm update cross-spawn --min-release-age-exclude=cross-spawn, and commit the lockfile."
  refute_output --partial "::error::"

  run cat "$GITHUB_OUTPUT"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| cross-spawn | 7.0.6 | [GHSA-ghv9-86vm-4v8m](https://github.com/advisories/GHSA-ghv9-86vm-4v8m) cross-spawn: Command injection on Windows when spawning batch files | critical | 7.1.0 | Warns until the fix passes the min-release-age on 2026-12-05 18:49 UTC, then fails |"
}

@test "the advisory fails once its fix passed the min-release-age, and npm ci still runs" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  export NOW=2026-12-05T18:50:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::error::The lockfile holds cross-spawn 7.0.6, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects. The first fixed version, 7.1.0, passed the min-release-age of 7 days on 2026-12-05 18:49 UTC. Run npm update cross-spawn, and commit the lockfile."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| Fails, as the fix passed the min-release-age on 2026-12-05 18:49 UTC |"
}

@test "without a min-release-age, a fix that came out fails at once" {
  lockfile spawn
  base_lockfile spawn

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "The first fixed version, 7.1.0, came out on 2026-11-28 18:49 UTC. Run npm update cross-spawn, and commit the lockfile."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "an advisory that the pull request brings in fails, as a plain npm update that undoes an early fix does" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  VERSION=7.1.2 base_lockfile clean

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::error::This pull request brings cross-spawn 7.0.6 into the lockfile, and the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects it. The lockfile of the base branch holds no version that the advisory affects. If the base branch took a fix early, take it again, with npm update cross-spawn --min-release-age-exclude=cross-spawn."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| Fails, as the pull request brings it in |"

  # The base branch alone decides, so nothing else is read.
  run grep -c advisories "$GH_LOG"
  assert_output 0
}

@test "a base branch without the lockfile counts every advisory as one that the pull request brings in" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::Could not download package-lock.json of the base branch, at base0: gh: Not Found (HTTP 404). So the check counts every advisory as one that this pull request brings in."
  assert_output --partial "::error::This pull request brings cross-spawn 7.0.6 into the lockfile"

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "outside a pull request, every advisory counts as one that the base branch holds" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  export BASE=""

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The lockfile holds cross-spawn 7.0.6"

  run grep -c contents "$GH_LOG"
  assert_output 0
}

@test "reads the lockfile of the base branch in the package's directory" {
  export DIRECTORY=./js/
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn js/package-lock.json

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The lockfile holds cross-spawn 7.0.6"

  run grep contents "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/widget/contents/js/package-lock.json?ref=base0"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "## Audit of the npm dependencies in js/package-lock.json"
}

@test "a compromised release fails the step, so that npm ci does not run, even when its issue was closed as not planned" {
  lockfile malware
  base_lockfile malware
  issues "3:closed:not_planned:GHSA-4x49-vf9v-38px"

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::The lockfile holds debug 4.4.2, a compromised release according to https://github.com/advisories/GHSA-4x49-vf9v-38px (debug@4.4.2 contains malware after npm account takeover). The job stops before npm ci installs it."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| debug | 4.4.2 | [GHSA-4x49-vf9v-38px](https://github.com/advisories/GHSA-4x49-vf9v-38px) debug@4.4.2 contains malware after npm account takeover | high | None | Stops the job before npm ci |"
}

@test "an advisory whose issue was closed as not planned is skipped" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  issues "12:closed:not_planned:GHSA-ghv9-86vm-4v8m"
  export NOW=2026-12-10T00:00:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::notice::The check skips the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, which affects cross-spawn 7.0.6, because acme/ci#12 was closed as not planned."
  refute_output --partial "::error::"

  run cat "$GITHUB_OUTPUT"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| Skipped, as [acme/ci#12](https://github.com/acme/ci/issues/12) was closed as not planned |"

  run grep -c advisories "$GH_LOG"
  assert_output 0
}

@test "an issue that is open or closed as completed skips nothing" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  issues "12:open::GHSA-ghv9-86vm-4v8m" "9:closed:completed:GHSA-ghv9-86vm-4v8m"
  export NOW=2026-12-10T00:00:00Z

  run bash "$SCRIPT"
  assert_success
  refute_output --partial "::notice::"

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "finds the advisory of an issue by its title when the body does not name it" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  jq -n '[{number: 4, state: "closed", state_reason: "not_planned",
    title: "Skip GHSA-ghv9-86vm-4v8m in cross-spawn", body: null}]' > "$STUB/issues.json"
  export NOW=2026-12-10T00:00:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "because acme/ci#4 was closed as not planned."
}

@test "issues that cannot be read skip nothing" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  issues "12:closed:not_planned:GHSA-ghv9-86vm-4v8m"
  export GH_ISSUES_FAIL=1
  export NOW=2026-12-10T00:00:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::Could not read the issues of acme/ci, so the check skips no advisory."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "takes the first fixed version of each version from the range that holds it" {
  printf 'min-release-age=7\n' > .npmrc
  OLD=6.0.5 NEW=7.1.2 lockfile spawn
  OLD=6.0.5 NEW=7.1.2 base_lockfile spawn

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The lockfile holds cross-spawn 6.0.5, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects. The first fixed version, 6.0.7, passes the min-release-age of 7 days on 2026-12-07 09:00 UTC."
  assert_output --partial "::warning::The lockfile holds cross-spawn 7.0.6, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects. The first fixed version, 7.1.0, passes the min-release-age of 7 days on 2026-12-05 18:49 UTC."
  refute_output --partial "7.1.2"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| cross-spawn | 6.0.5 | [GHSA-ghv9-86vm-4v8m]"
  assert_line --partial "| critical | 6.0.7 | Warns until the fix passes the min-release-age on 2026-12-07 09:00 UTC, then fails |"
  assert_line --partial "| cross-spawn | 7.0.6 | [GHSA-ghv9-86vm-4v8m]"
  assert_line --partial "| critical | 7.1.0 | Warns until the fix passes the min-release-age on 2026-12-05 18:49 UTC, then fails |"
}

@test "a version whose fix passed the min-release-age fails, though another version waits" {
  printf 'min-release-age=7\n' > .npmrc
  OLD=6.0.5 lockfile spawn
  OLD=6.0.5 base_lockfile spawn
  export NOW=2026-12-06T00:00:00Z

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The lockfile holds cross-spawn 6.0.5"
  assert_output --partial "::error::The lockfile holds cross-spawn 7.0.6"

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "an advisory that no release fixes fails" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  jq '.vulnerabilities[].first_patched_version = null' \
    "$STUB/advisories/GHSA-ghv9-86vm-4v8m.json" > advisory.json
  mv advisory.json "$STUB/advisories/GHSA-ghv9-86vm-4v8m.json"

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::error::The lockfile holds cross-spawn 7.0.6, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects, and no release fixes it. To skip the advisory, close its issue in acme/ci as not planned. The daily audit of blockr.ci opens that issue."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "an advisory or a publish time that cannot be read fails" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile spawn
  rm "$STUB/times/cross-spawn.json"

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::Could not read from the npm registry when the versions of cross-spawn were published."
  assert_output --partial "::error::The lockfile holds cross-spawn 7.0.6, which the advisory https://github.com/advisories/GHSA-ghv9-86vm-4v8m, rated critical, affects. The check could not read which version fixes it, or when that version was published."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"

  rm "$STUB/advisories/GHSA-ghv9-86vm-4v8m.json"
  : > "$GITHUB_OUTPUT"

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::Could not read the advisory GHSA-ghv9-86vm-4v8m from the GitHub advisory database."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"
}

@test "a min-release-age-exclude in .npmrc fails, and npm ci still runs" {
  printf 'min-release-age=7\nmin-release-age-exclude[]=cross-spawn\n' > .npmrc
  lockfile clean

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::error::The file .npmrc sets min-release-age-exclude. That lets every later release of the packages it names skip the min-release-age. Remove the setting, and take a fix early on the command line instead, with npm update <package> --min-release-age-exclude=<package>."

  run cat "$GITHUB_OUTPUT"
  assert_output "failed=true"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "The file .npmrc sets min-release-age-exclude."
}

@test "a commented-out min-release-age-exclude passes" {
  printf 'min-release-age=7\n# min-release-age-exclude=cross-spawn\n' > .npmrc
  lockfile clean

  run bash "$SCRIPT"
  assert_success

  run cat "$GITHUB_OUTPUT"
  assert_output ""
}

@test "ignores an advisory rated moderate" {
  lockfile moderate

  run bash "$SCRIPT"
  assert_success
  refute_output --partial "::"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "No version in the lockfile has an advisory of high or critical severity, or one of a compromised release."
}

@test "an audit that fails fails the step, with what npm says" {
  lockfile error

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::The audit of package-lock.json failed: request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed, reason: getaddrinfo EAI_AGAIN registry.npmjs.org"
}

@test "an audit of the base branch that fails counts every advisory as one that the pull request brings in" {
  printf 'min-release-age=7\n' > .npmrc
  lockfile spawn
  base_lockfile error

  run bash "$SCRIPT"
  assert_success
  assert_output --partial "::warning::The audit of package-lock.json on the base branch failed: request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed"
  assert_output --partial "::error::This pull request brings cross-spawn 7.0.6 into the lockfile"
}
