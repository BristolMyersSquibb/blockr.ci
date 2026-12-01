#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../../audit/audit.sh"
  cd "$BATS_TEST_TMPDIR"

  export ORG=acme
  export BRANCHES="js-state main"
  export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
  export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
  export STUB="$BATS_TEST_TMPDIR/stub"
  export GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export NPM_LOG="$BATS_TEST_TMPDIR/npm.log"
  export WRITES="$BATS_TEST_TMPDIR/writes.log"
  export ISSUES_REPO=acme/ci
  export NOW=2026-12-01T00:00:00Z
  mkdir -p "$RUNNER_TEMP" "$STUB/graphql" "$STUB/contents" "$STUB/audit" \
    "$STUB/advisories" "$STUB/times" bin
  : > "$GITHUB_STEP_SUMMARY"
  : > "$GH_LOG"
  echo '[]' > "$STUB/issues.json"

  # A gh that records its arguments.  It answers the GraphQL query for a
  # branch with the pages in $STUB/graphql/<branch>.<page>.json, as
  # gh api --paginate prints them, a download with the file in
  # $STUB/contents/<repo>/<branch>/<path>, the issues with
  # $STUB/issues.json, and an advisory with $STUB/advisories/<id>.json.
  # A file that is missing fails, as gh fails on a 404.
  # It records a write of an issue in $WRITES.
  cat > bin/gh <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
args="$*"
filter=.
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jq) filter=$2; shift ;;
    -X | -f) write=1 ;;
    expression=refs/heads/*)
      branch=${1#expression=refs/heads/}
      branch=${branch%%:*} ;;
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
if [ -n "${branch:-}" ]; then
  pages=("$STUB/graphql/$branch".*.json)
  if [ -e "${pages[0]}" ]; then
    cat "${pages[@]}"
  else
    echo '{ "data": { "organization": { "repositories": { "nodes": [] } } } }'
  fi
elif [ -n "${write:-}" ]; then
  printf '%s\n' "$args" >> "$WRITES"
  echo '{ "number": 101 }'
elif [ -f "${file:-}" ]; then
  jq -r "$filter" "$file" 2> /dev/null || cat "$file"
else
  echo '{ "message": "Not Found", "status": "404" }'
  exit 1
fi
STUB

  # An npm that records its arguments and answers an audit with the report
  # in $STUB/audit/<name>.json, where <name> is the name in the lockfile.
  # It exits 1 on any report but the clean one, as npm does on a finding
  # or an error.
  # It answers npm view with the publish times in $STUB/times/<package>.json.
  cat > bin/npm <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NPM_LOG"
if [ "$1" = view ]; then
  exec cat "$STUB/times/$2.json"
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
  # with findings, chalk and debug carry advisories of their own, which
  # are critical and high.  The fix of chalk passed the min-release-age
  # of 7 days, and that of debug passes it on 2026-12-07.  The package
  # wrap is flagged only through the copy of debug that it holds, and ms
  # has a moderate advisory alone.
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
          "range": "=4.4.2"
        }
      ],
      "effects": ["wrap"],
      "range": "",
      "nodes": ["node_modules/debug", "node_modules/wrap/node_modules/debug"],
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

  # What npm prints when it cannot reach the registry.
  cat > "$STUB/audit/error.json" <<'JSON'
{
  "message": "request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed, reason: getaddrinfo EAI_AGAIN registry.npmjs.org",
  "error": { "summary": "", "detail": "" }
}
JSON

  advisory GHSA-2v46-p5h4-248w chalk 5.6.2 2025-09-09T00:00:00.000Z
  advisory GHSA-4x49-vf9v-38px debug 4.4.3 2026-11-30T12:00:00.000Z
}

# Writes an advisory of PACKAGE whose first patched version is VERSION to
# the advisory database, and when VERSION was published.
advisory() {
  jq -n --arg package "$2" --arg version "$3" '{vulnerabilities: [
    {package: {ecosystem: "npm", name: $package}, first_patched_version: $version}]}' \
    > "$STUB/advisories/$1.json"
  jq -n --arg version "$3" --arg time "$4" '{($version): $time}' > "$STUB/times/$2.json"
}

# Writes the report REPORT, as the one with findings changed by FILTER.
derive() {
  jq "$2" "$STUB/audit/findings.json" > "$STUB/audit/$1.json"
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

# Puts a lockfile on a branch of a repo, at a path, with an .npmrc that
# sets a min-release-age of 7 days.  Its name selects the report that npm
# answers its audit with.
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
      "node_modules/debug": { version: "4.4.2" },
      "node_modules/ms": { version: "2.1.3" },
      "node_modules/wrap": { version: "1.0.0" },
      "node_modules/wrap/node_modules/debug": { version: "4.4.1" }
    }
  }' > "$file"
  echo 'min-release-age=7' > "$(dirname "$file")/.npmrc"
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

  run grep package-lock.json "$GH_LOG"
  assert_output "api -H Accept: application/vnd.github.raw repos/acme/alpha/contents/package-lock.json?ref=js-state"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | no advisory |"
}

@test "runs the check of a pull request on the lockfile alone" {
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

  run grep -c package-lock.json "$GH_LOG"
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

@test "fails where the check of a pull request fails, and opens an issue per advisory" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings
  export UPDATE_ISSUES=true

  run bash "$SCRIPT"
  assert_failure
  assert_line --partial "::error::The advisory GHSA-2v46-p5h4-248w, rated critical, affects chalk =5.6.1, and the lockfile holds 5.6.1: https://github.com/advisories/GHSA-2v46-p5h4-248w. Its first fixed version, 5.6.2, passed the min-release-age"
  assert_line --partial "::warning::The advisory GHSA-4x49-vf9v-38px"

  run cat "$WRITES"
  assert_line "api repos/acme/ci/labels -f name=npm-audit -f color=b60205"
  assert_line "api repos/acme/ci/issues -f title=Advisory GHSA-2v46-p5h4-248w in \`chalk\`, rated critical -f body=The advisory [GHSA-2v46-p5h4-248w](https://github.com/advisories/GHSA-2v46-p5h4-248w), “Malware in chalk”, affects these lockfiles."
  assert_line "| acme/alpha | js-state | package-lock.json | debug | 4.4.1, 4.4.2 | 4.4.3 | 2026-12-07 12:00 UTC |"
  assert_line "npm update debug --min-release-age-exclude=debug"
  refute_output --partial "wrap"
  refute_output --partial "GHSA-0000-0000-0000"

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | 2 advisories |"
  assert_line "- Opened an issue for GHSA-2v46-p5h4-248w."
  assert_line "- Opened an issue for GHSA-4x49-vf9v-38px."
}

@test "an advisory whose fix is younger than the min-release-age leaves the run green" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json waiting
  derive waiting 'del(.vulnerabilities.chalk)'

  run bash "$SCRIPT"
  assert_success
  assert_line --partial "passes the min-release-age on 2026-12-07 12:00 UTC"
}

@test "a compromised release fails the run, and its issue says that nothing skips it" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json compromised
  derive compromised 'del(.vulnerabilities.chalk) | .vulnerabilities.debug.via[0].cwe = ["CWE-506"]'
  export UPDATE_ISSUES=true

  run bash "$SCRIPT"
  assert_failure

  run cat "$WRITES"
  assert_line "The advisory marks a compromised release, which the check of a pull request stops before \`npm ci\` installs it. No issue can skip it."
}

@test "on a pull request, writes no issue, and lists what it would write" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings

  run bash "$SCRIPT"
  assert_failure
  [ ! -e "$WRITES" ]

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "The audit writes no issue on a pull request."
  assert_line "- Would open an issue for GHSA-2v46-p5h4-248w."
}

@test "updates the issue of an advisory, reopens it, and closes the issue of one that is gone" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings
  echo '[{"number": 5, "title": "Advisory GHSA-4x49-vf9v-38px in `debug`", "state": "open"},
    {"number": 6, "title": "Advisory GHSA-2v46-p5h4-248w in `chalk`", "state": "closed", "state_reason": "completed"},
    {"number": 7, "title": "Advisory GHSA-9999-9999-9999 in `left-pad`", "state": "open"}]' > "$STUB/issues.json"
  export UPDATE_ISSUES=true

  run bash "$SCRIPT"
  assert_failure

  run cat "$WRITES"
  assert_line --partial "api -X PATCH repos/acme/ci/issues/5 -f title=Advisory GHSA-4x49-vf9v-38px in \`debug\`"
  assert_line --partial "api -X PATCH repos/acme/ci/issues/6 -f title=Advisory GHSA-2v46-p5h4-248w in \`chalk\`"
  assert_line "api -X PATCH repos/acme/ci/issues/7 -f state=closed -f state_reason=completed"
  run grep -c -- "-f state=open$" "$WRITES"
  assert_output 2

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "- Updated #5, the issue of GHSA-4x49-vf9v-38px."
  assert_line "- Closed #7, the issue of GHSA-9999-9999-9999."
}

@test "leaves an issue closed as not planned alone, and closes none while a lockfile fails" {
  add_repo js-state acme/alpha false "$(caller .)"
  add_repo js-state acme/beta false "$(caller .)"
  add_lockfile acme/alpha js-state package-lock.json findings
  echo '[{"number": 5, "title": "Advisory GHSA-4x49-vf9v-38px in `debug`", "state": "closed", "state_reason": "not_planned"},
    {"number": 7, "title": "Advisory GHSA-9999-9999-9999 in `left-pad`", "state": "open"}]' > "$STUB/issues.json"
  export UPDATE_ISSUES=true

  run bash "$SCRIPT"
  assert_failure
  assert_line --partial "The check skips it, since acme/ci#5 is closed as not planned."

  run cat "$WRITES"
  refute_output --partial "issues/5"
  refute_output --partial "issues/7"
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
  assert_line "::error::The audit of the lockfile failed: request to https://registry.npmjs.org/-/npm/v1/security/advisories/bulk failed, reason: getaddrinfo EAI_AGAIN registry.npmjs.org"
  assert_line "::error::The audit of package-lock.json of acme/alpha@js-state failed."

  run cat "$GITHUB_STEP_SUMMARY"
  assert_line "| acme/alpha | js-state | package-lock.json | Audit failed |"
  refute_line --partial "No version"
}
