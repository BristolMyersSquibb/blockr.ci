#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../../audit/audit.sh"
  cd "$BATS_TEST_TMPDIR"

  export ORG=acme
  export BRANCHES="js-state main"
  export ISSUES_REPO=acme/ci
  export UPDATE_ISSUES=true
  export NOW=2026-12-01T12:00:00Z
  export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
  export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  export STUB="$BATS_TEST_TMPDIR/stub"
  export GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export NPM_LOG="$BATS_TEST_TMPDIR/npm.log"
  export WRITES="$BATS_TEST_TMPDIR/writes.log"
  mkdir -p "$RUNNER_TEMP" "$STUB/graphql" "$STUB/contents" "$STUB/audit" \
    "$STUB/advisories" "$STUB/times" bin
  : > "$GITHUB_STEP_SUMMARY"
  : > "$GH_LOG"
  : > "$NPM_LOG"
  : > "$WRITES"

  # A gh that records its arguments.  It answers the GraphQL query for a
  # branch with the pages in $STUB/graphql/<branch>.<page>.json, as
  # gh api --paginate prints them, a download with the file in
  # $STUB/contents/<repo>/<branch>/<path>, a read of an advisory with
  # $STUB/advisories/<id>.json, and the list of issues with
  # $STUB/issues.json, or an empty list.  The label npm-audit exists once
  # $STUB/label does.  A file that is missing fails, as gh fails on a 404.
  # A write appends its method, its endpoint and its payload to $WRITES,
  # and a new issue gets the number 101.
  cat > bin/gh <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
not_found() {
  echo '{ "message": "Not Found", "status": "404" }'
  echo 'gh: Not Found (HTTP 404)' >&2
  exit 1
}
if [ "$2" = graphql ]; then
  for arg; do
    case "$arg" in
      expression=refs/heads/*)
        branch=${arg#expression=refs/heads/}
        branch=${branch%%:*} ;;
    esac
  done
  pages=("$STUB/graphql/$branch".*.json)
  if [ -e "${pages[0]}" ]; then
    cat "${pages[@]}"
  else
    echo '{ "data": { "organization": { "repositories": { "nodes": [] } } } }'
  fi
  exit 0
fi
shift
method=GET
input=""
endpoint=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    --input) input=$2; [ "$method" = GET ] && method=POST; shift ;;
    -f) [ "$method" = GET ] && method=POST; shift ;;
    -H) shift ;;
    --paginate) ;;
    *) endpoint=$1 ;;
  esac
  shift
done
if [ "$method" != GET ]; then
  payload=""
  if [ "$input" = - ]; then
    payload=$(jq -c .)
  fi
  printf '%s %s %s\n' "$method" "$endpoint" "$payload" >> "$WRITES"
  if [ -n "${GH_WRITE_FAIL:-}" ]; then
    echo 'gh: Server Error (HTTP 500)' >&2
    exit 1
  fi
  case "$endpoint" in
    */labels) touch "$STUB/label"; echo '{}' ;;
    */issues) echo '{ "number": 101 }' ;;
    *) echo '{}' ;;
  esac
  exit 0
fi
file=""
case "$endpoint" in
  repos/*/contents/*)
    rest=${endpoint#repos/}
    repo=${rest%%/contents/*}
    rest=${rest#*/contents/}
    file="$STUB/contents/$repo/${rest##*\?ref=}/${rest%%\?ref=*}" ;;
  advisories/*)
    file="$STUB/advisories/${endpoint#advisories/}.json" ;;
  repos/*/issues\?*)
    if [ -n "${GH_ISSUES_FAIL:-}" ]; then
      not_found
    elif [ -f "$STUB/issues.json" ]; then
      file="$STUB/issues.json"
    else
      echo '[]'
      exit 0
    fi ;;
  repos/*/labels/*)
    file="$STUB/label" ;;
esac
if [ -n "$file" ] && [ -f "$file" ]; then
  cat "$file"
else
  not_found
fi
STUB

  # An npm that records its arguments and answers an audit with the report
  # in $STUB/audit/<name>.json, where <name> is the name in the lockfile.
  # It exits 1 on any report but the clean one, as npm does on a finding
  # or an error.  It answers npm view <package> time with
  # $STUB/times/<package>.json.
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

  # The reports, in the shape that npm audit --json prints.  In the one
  # with findings, chalk and debug carry advisories of their own, of
  # compromised releases, which are critical and high.  The package wrap
  # is flagged only through the copy of debug that it holds, and ms has a
  # moderate advisory alone.  In spawn, cross-spawn has a critical
  # advisory that a release fixes.
  cat > "$STUB/audit/clean.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {},
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 0, "high": 0, "critical": 0, "total": 0 }
  }
}
JSON

  cat > "$STUB/audit/findings.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {
    "chalk": {
      "name": "chalk",
      "severity": "critical",
      "isDirect": true,
      "via": [
        {
          "source": 1107375,
          "name": "chalk",
          "dependency": "chalk",
          "title": "Malware in chalk",
          "url": "https://github.com/advisories/GHSA-2v46-p5h4-248w",
          "severity": "critical",
          "cwe": ["CWE-506"],
          "range": "=5.6.1"
        }
      ],
      "effects": [],
      "range": "",
      "nodes": ["node_modules/chalk"],
      "fixAvailable": false
    },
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
      "effects": ["wrap"],
      "range": "",
      "nodes": ["node_modules/debug"],
      "fixAvailable": false
    },
    "wrap": {
      "name": "wrap",
      "severity": "high",
      "isDirect": true,
      "via": ["debug"],
      "effects": [],
      "range": "1.0.0",
      "nodes": ["node_modules/wrap"],
      "fixAvailable": false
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
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 1, "high": 2, "critical": 1, "total": 4 }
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
      "via": [
        {
          "source": 1250823,
          "name": "cross-spawn",
          "dependency": "cross-spawn",
          "title": "cross-spawn: Command injection on Windows when spawning batch files",
          "url": "https://github.com/advisories/GHSA-ghv9-86vm-4v8m",
          "severity": "critical",
          "cwe": ["CWE-78"],
          "range": ">=7.0.0 <7.1.0"
        }
      ],
      "nodes": ["node_modules/cross-spawn"]
    }
  },
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 0, "high": 0, "critical": 1, "total": 1 }
  }
}
JSON

  cat > "$STUB/audit/pipe.json" <<'JSON'
{
  "auditReportVersion": 2,
  "vulnerabilities": {
    "chalk": {
      "name": "chalk",
      "severity": "high",
      "via": [
        {
          "title": "Reads a | from the input",
          "url": "https://github.com/advisories/GHSA-1111-1111-1111",
          "severity": "high"
        }
      ],
      "nodes": ["node_modules/chalk"]
    }
  },
  "metadata": {
    "vulnerabilities": { "info": 0, "low": 0, "moderate": 0, "high": 1, "critical": 0, "total": 1 }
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

  cat > "$STUB/advisories/GHSA-ghv9-86vm-4v8m.json" <<'JSON'
{
  "ghsa_id": "GHSA-ghv9-86vm-4v8m",
  "vulnerabilities": [
    {
      "package": { "ecosystem": "npm", "name": "cross-spawn" },
      "vulnerable_version_range": ">= 7.0.0, < 7.1.0",
      "first_patched_version": "7.1.0"
    }
  ]
}
JSON

  cat > "$STUB/advisories/GHSA-2v46-p5h4-248w.json" <<'JSON'
{
  "ghsa_id": "GHSA-2v46-p5h4-248w",
  "vulnerabilities": [
    {
      "package": { "ecosystem": "npm", "name": "chalk" },
      "vulnerable_version_range": "= 5.6.1",
      "first_patched_version": null
    }
  ]
}
JSON

  cat > "$STUB/times/cross-spawn.json" <<'JSON'
{
  "7.0.6": "2024-11-18T13:59:52.129Z",
  "7.1.0": "2026-11-28T18:48:48.179Z"
}
JSON
}

# Adds a repo to the GraphQL reply for a branch, on page PAGE (1 by
# default): its name, whether it is archived, and the text of each of its
# workflows on the branch.  A repo without workflows there gets a null
# object, as one without the branch does.
add_repo() {
  local branch=$1 name=$2 archived=$3
  shift 3
  local page="$STUB/graphql/$branch.${PAGE:-1}.json"
  if [ ! -f "$page" ]; then
    echo '{ "data": { "organization": { "repositories": { "nodes": [] } } } }' > "$page"
  fi
  jq --arg name "$name" --argjson archived "$archived" '
    .data.organization.repositories.nodes += [{
      nameWithOwner: $name,
      isArchived: $archived,
      object: (if $ARGS.positional == [] then null
               else { entries: [$ARGS.positional[] | { object: { text: . } }] } end)
    }]' "$page" --args "$@" > "$page.new"
  mv "$page.new" "$page"
}

# A workflow that calls ci.yaml with typescript-dir set to its argument.
caller() {
  printf 'jobs:\n  ci:\n    uses: acme/ci/.github/workflows/ci.yaml@main\n    with:\n      typescript-dir: %s\n' "$1"
}

# Puts a lockfile on a branch of a repo, at a path.  Its name selects the
# report that npm answers its audit with.
add_lockfile() {
  local repo=$1 branch=$2 path=$3 report=$4
  local file="$STUB/contents/$repo/$branch/$path"
  mkdir -p "$(dirname "$file")"
  jq -n --arg report "$report" '{
    name: $report,
    lockfileVersion: 3,
    packages: {
      "": { name: $report },
      "node_modules/chalk": { version: "5.6.1" },
      "node_modules/cross-spawn": { version: "7.0.6" },
      "node_modules/debug": { version: "4.4.2" },
      "node_modules/ms": { version: "2.1.3" },
      "node_modules/wrap": { version: "1.0.0" },
      "node_modules/wrap/node_modules/debug": { version: "4.4.1" }
    }
  }' > "$file"
}

# Puts an .npmrc with a min-release-age of 7 days on a branch of a repo,
# at a path.
add_npmrc() {
  local repo=$1 branch=$2 path=$3
  local file="$STUB/contents/$repo/$branch/$path"
  mkdir -p "$(dirname "$file")"
  printf 'min-release-age=7\nstrict-allow-scripts=true\n' > "$file"
}

# Writes the list of issues: each argument is number:state:reason:id.
add_issues() {
  local spec
  for spec; do
    IFS=: read -r number state reason id <<< "$spec"
    jq -n --argjson number "$number" --arg state "$state" --arg reason "$reason" \
      --arg id "$id" '{
      number: $number, state: $state,
      state_reason: (if $reason == "" then null else $reason end),
      title: "Advisory \($id)",
      body: "<!-- npm-audit: \($id) -->\nAn old body."
    }'
  done | jq -s . > "$STUB/issues.json"
}

@test "audits the lockfile of each repo whose workflows set typescript-dir" {
  add_repo js-state acme/alpha false "$(caller "'.'")"
  add_repo js-state acme/beta false 'jobs:
  ci:
    uses: acme/ci/.github/workflows/ci.yaml@main'
  add_repo js-state acme/gamma false
  add_repo js-state acme/delta true "$(caller "'.'")"
  add_lockfile acme/alpha js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run grep contents/package-lock.json "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/alpha/contents/package-lock.json?ref=js-state"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | no advisory |"
  assert_line "No version in these lockfiles has an advisory of high or critical severity, or one of a compromised release."
}

@test "runs npm audit on the lockfile alone" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run cat "$NPM_LOG"
  assert_output --regexp "^audit --package-lock-only --json --prefix $RUNNER_TEMP/audit\.[A-Za-z0-9]+$"
}

@test "reads the lockfile in typescript-dir" {
  add_repo js-state acme/alpha false "$(caller js)"
  add_repo js-state acme/beta false "$(caller '"./inst/js/"')"
  add_repo js-state acme/gamma false "$(caller "'.' # the root")"
  add_lockfile acme/alpha js-state js/package-lock.json clean
  add_lockfile acme/beta js-state inst/js/package-lock.json clean
  add_lockfile acme/gamma js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | js/package-lock.json | no advisory |"
  assert_line "| acme/beta | js-state | inst/js/package-lock.json | no advisory |"
  assert_line "| acme/gamma | js-state | package-lock.json | no advisory |"
}

@test "skips a typescript-dir that is empty, commented out or an input" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_repo js-state acme/beta false "$(caller "''")" \
    'jobs:
  ci:
    with:
      # typescript-dir: js
      image: true' \
    'on:
  workflow_call:
    inputs:
      typescript-dir:
        type: string
jobs:
  typescript:
    if: inputs.typescript-dir != '"''"'
    defaults:
      run:
        working-directory: ${{ inputs.typescript-dir }}'
  add_lockfile acme/alpha js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run grep contents "$GH_LOG"
  assert_output --partial "acme/alpha"
  refute_output --partial "acme/beta"
}

@test "audits each branch, and a lockfile once per branch" {
  add_repo js-state acme/alpha false "$(caller .)" "$(caller .)"
  add_repo main acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json clean
  add_lockfile acme/alpha main package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run grep -c contents/package-lock.json "$GH_LOG"
  assert_output 2

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | no advisory |"
  assert_line "| acme/alpha | main | package-lock.json | no advisory |"
}

@test "asks for public repos only" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run cat "$GH_LOG"
  assert_output --partial "privacy: PUBLIC"
}

@test "reads the repos of every page" {
  PAGE=1 add_repo js-state acme/alpha false "$(caller .)"
  PAGE=2 add_repo js-state acme/omega false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json clean
  add_lockfile acme/omega js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_success

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | no advisory |"
  assert_line "| acme/omega | js-state | package-lock.json | no advisory |"
}

@test "no caller found: fails, so that a broken query does not pass" {
  add_repo js-state acme/beta false 'jobs: {}'

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::Found no public repo of acme with a workflow on js-state or main that sets typescript-dir."

  run grep -c contents "$GH_LOG"
  assert_output 0
}

@test "a compromised release fails the run, and the summary lists it" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::The lockfile package-lock.json of acme/alpha@js-state holds versions with 2 advisories that fail the check of a pull request."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | 1 critical, 2 high, 1 moderate |"
  assert_line "| acme/alpha | js-state | chalk | 5.6.1 | critical | [GHSA-2v46-p5h4-248w](https://github.com/advisories/GHSA-2v46-p5h4-248w) Malware in chalk | None | Stops the job before npm ci |"
  assert_line "| acme/alpha | js-state | debug | 4.4.2 | high | [GHSA-4x49-vf9v-38px](https://github.com/advisories/GHSA-4x49-vf9v-38px) debug@4.4.2 contains malware after npm account takeover | None | Stops the job before npm ci |"
  refute_line --partial "No version"
}

@test "lists no package flagged only through a dependency, no version outside the range, and no moderate advisory" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings

  run bash "$SCRIPT"
  assert_failure

  run cat "$GITHUB_STEP_SUMMARY"
  refute_line --partial "| wrap |"
  refute_line --partial "| 4.4.1 |"
  refute_line --partial "| ms |"
}

@test "escapes a pipe in the title of an advisory, which would split its row" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json pipe

  run bash "$SCRIPT"
  assert_failure

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | chalk | 5.6.1 | high | [GHSA-1111-1111-1111](https://github.com/advisories/GHSA-1111-1111-1111) Reads a \| from the input | None | Fails, as the first fixed version or its publish time is unknown |"
}

@test "a lockfile that cannot be downloaded fails the run, and the others are still audited" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_repo js-state acme/beta false "$(caller .)"
  add_lockfile acme/beta js-state package-lock.json clean

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::Could not download package-lock.json of acme/alpha@js-state."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | Download failed |"
  assert_line "| acme/beta | js-state | package-lock.json | no advisory |"
  refute_line --partial "No version"
}

@test "an audit that fails fails the run, with what npm says" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json error

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::The audit of package-lock.json of acme/alpha@js-state failed: request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed, reason: getaddrinfo EAI_AGAIN registry.npmjs.org"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | Audit failed |"
  refute_line --partial "No version"
}

@test "an advisory whose fix is younger than the min-release-age of the .npmrc beside the lockfile leaves the run green" {
  add_repo js-state acme/alpha false "$(caller js)"
  add_lockfile acme/alpha js-state js/package-lock.json spawn
  add_npmrc acme/alpha js-state js/.npmrc

  run bash "$SCRIPT"
  assert_success
  refute_output --partial "::error::"

  run grep contents/js/.npmrc "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/alpha/contents/js/.npmrc?ref=js-state"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | cross-spawn | 7.0.6 | critical | [GHSA-ghv9-86vm-4v8m](https://github.com/advisories/GHSA-ghv9-86vm-4v8m) cross-spawn: Command injection on Windows when spawning batch files | 7.1.0 | Warns until the fix passes the min-release-age on 2026-12-05 18:49 UTC, then fails |"
}

@test "a fix that passed the min-release-age fails the run" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  export NOW=2026-12-06T00:00:00Z

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::The lockfile package-lock.json of acme/alpha@js-state holds versions with 1 advisories that fail the check of a pull request."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| 7.1.0 | Fails, as the fix passed the min-release-age on 2026-12-05 18:49 UTC |"
}

@test "a repo without an .npmrc sets no min-release-age" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn

  run bash "$SCRIPT"
  assert_failure

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| 7.1.0 | Fails, as the fix passed the min-release-age on 2026-11-28 18:49 UTC |"
}

@test "opens one issue per advisory, labelled npm-audit, and creates the label" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_repo js-state acme/beta false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_lockfile acme/beta js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  add_npmrc acme/beta js-state .npmrc

  run bash "$SCRIPT"
  assert_success

  run cut -d ' ' -f 1,2 "$WRITES"
  assert_output "POST repos/acme/ci/labels
POST repos/acme/ci/issues"

  run bash -c "grep ' repos/acme/ci/issues ' '$WRITES' | cut -d ' ' -f 3- | jq -r '.title, .labels[], .body'"
  assert_line --index 0 'Advisory GHSA-ghv9-86vm-4v8m in `cross-spawn`, rated critical'
  assert_line --index 1 "npm-audit"
  assert_line --index 2 "<!-- npm-audit: GHSA-ghv9-86vm-4v8m -->"
  assert_line "| acme/alpha | js-state | package-lock.json | cross-spawn | 7.0.6 | 7.1.0 | Warns until the fix passes the min-release-age on 2026-12-05 18:49 UTC, then fails |"
  assert_line "| acme/beta | js-state | package-lock.json | cross-spawn | 7.0.6 | 7.1.0 | Warns until the fix passes the min-release-age on 2026-12-05 18:49 UTC, then fails |"
  assert_line "npm update cross-spawn --min-release-age-exclude=cross-spawn"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Opened #101 for GHSA-ghv9-86vm-4v8m."
}

@test "with UPDATE_ISSUES other than true, writes no issue and lists what it would write" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  add_issues "5:open::GHSA-1234-5678-9abc"
  export UPDATE_ISSUES=false

  run bash "$SCRIPT"
  assert_success

  run cat "$WRITES"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Would open an issue for GHSA-ghv9-86vm-4v8m."
  assert_line "- Would close #5, the issue of GHSA-1234-5678-9abc."
}

@test "updates an open issue whose body changed, and leaves one that did not alone" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  add_issues "7:open::GHSA-ghv9-86vm-4v8m"

  run bash "$SCRIPT"
  assert_success

  run cut -d ' ' -f 1,2 "$WRITES"
  assert_output "PATCH repos/acme/ci/issues/7"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Updated #7 for GHSA-ghv9-86vm-4v8m."

  cut -d ' ' -f 3- "$WRITES" |
    jq -s '[.[0] + {number: 7, state: "open", state_reason: null}]' > "$STUB/issues.json"
  : > "$WRITES"

  run bash "$SCRIPT"
  assert_success

  run cat "$WRITES"
  assert_output ""
}

@test "reopens an issue closed as completed, with a comment" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  add_issues "7:closed:completed:GHSA-ghv9-86vm-4v8m"

  run bash "$SCRIPT"
  assert_success

  run cut -d ' ' -f 1,2 "$WRITES"
  assert_output "POST repos/acme/ci/issues/7/comments
PATCH repos/acme/ci/issues/7"

  run bash -c "tail -n 1 '$WRITES' | cut -d ' ' -f 3- | jq -r .state"
  assert_output "open"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Reopened #7 for GHSA-ghv9-86vm-4v8m."
}

@test "leaves an issue closed as not planned alone, and skips its advisory" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_issues "7:closed:not_planned:GHSA-ghv9-86vm-4v8m"

  run bash "$SCRIPT"
  assert_success

  run cat "$WRITES"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line --partial "| Skipped, as [acme/ci#7](https://github.com/acme/ci/issues/7) was closed as not planned |"
}

@test "reopens the issue of a compromised release that was closed as not planned" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings
  add_issues "3:closed:not_planned:GHSA-2v46-p5h4-248w"

  run bash "$SCRIPT"
  assert_failure

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Reopened #3 for GHSA-2v46-p5h4-248w."
  assert_line --partial "| chalk | 5.6.1 | critical | [GHSA-2v46-p5h4-248w](https://github.com/advisories/GHSA-2v46-p5h4-248w) Malware in chalk | None | Stops the job before npm ci |"
}

@test "closes an open issue whose advisory no lockfile holds any more, with a comment" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json clean
  add_issues "5:open::GHSA-ghv9-86vm-4v8m" "6:closed:not_planned:GHSA-1234-5678-9abc"

  run bash "$SCRIPT"
  assert_success

  run cut -d ' ' -f 1,2 "$WRITES"
  assert_output "POST repos/acme/ci/issues/5/comments
PATCH repos/acme/ci/issues/5"

  run bash -c "tail -n 1 '$WRITES' | cut -d ' ' -f 3- | jq -c ."
  assert_output '{"state":"closed","state_reason":"completed"}'

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Closed #5 for GHSA-ghv9-86vm-4v8m."
}

@test "closes no issue while a lockfile cannot be downloaded" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_repo js-state acme/beta false "$(caller .)"
  add_lockfile acme/beta js-state package-lock.json clean
  add_issues "5:open::GHSA-ghv9-86vm-4v8m"

  run bash "$SCRIPT"
  assert_failure

  run cat "$WRITES"
  assert_output ""

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Closed no issue, since a lockfile could not be downloaded or audited."
}

@test "issues that cannot be read fail the run, and none is written" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  export GH_ISSUES_FAIL=1

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::Could not read the issues of acme/ci, so the audit skips no advisory, and writes no issue."

  run cat "$WRITES"
  assert_output ""
}

@test "an issue that cannot be written fails the run" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json spawn
  add_npmrc acme/alpha js-state .npmrc
  add_issues "7:open::GHSA-ghv9-86vm-4v8m"
  export GH_WRITE_FAIL=1

  run bash "$SCRIPT"
  assert_failure
  assert_output --partial "::error::Could not update #7, the issue of GHSA-ghv9-86vm-4v8m in acme/ci."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Could not update #7, the issue of GHSA-ghv9-86vm-4v8m."
}
