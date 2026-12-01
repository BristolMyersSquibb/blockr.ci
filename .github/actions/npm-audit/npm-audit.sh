#!/usr/bin/env bash
# Audits the lockfile of a package before npm ci installs it, for the
# npm-audit action.
# The typescript and pkgdown-dev jobs of ci.yaml and the pkgdown job of
# pkgdown.yaml run the action, in the directory of the package.
#
# The command `npm audit --package-lock-only` checks the versions in the
# lockfile against the advisories that the npm registry serves, and
# installs nothing.
# Of what it finds, the check looks at each advisory rated high or
# critical, and at each that marks a release as compromised, whatever
# its severity.
# Such an advisory carries CWE-506, Embedded Malicious Code.
#
# A compromised release fails the step, so that npm ci and the steps
# after it do not run.
# No issue can skip one.
#
# Any other advisory lets npm ci and the steps after it run.
# The step sets its output failed instead, and the job fails at its last
# step.
# An advisory sets failed in these cases.
#   - The lockfile of the base branch holds no version that the advisory
#     affects, so the pull request brought it in.
#   - The base branch holds it too, and its first fixed version passed
#     the min-release-age of the package's .npmrc.
#     Then npm update takes the fix.
#   - No release fixes it.
#   - The check cannot tell which version fixes it, or when that version
#     was published.
# An advisory that the base branch holds too, and whose first fixed
# version is younger than the min-release-age, warns instead.
# The warning gives the time when that version passes the min-release-age.
# Outside a pull request there is no base branch, and the check judges
# every advisory as one that the base branch holds.
#
# An advisory whose issue in ISSUES_REPO is closed as not planned is
# skipped.
# The daily audit (.github/audit/audit.sh) opens that issue.
#
# A min-release-age-exclude in the .npmrc sets failed as well.
# The exemption of npm names a whole package, so one in .npmrc would let
# every later release of the package skip the min-release-age.
# A fix is taken early on the command line instead.
#
# Env vars: DIRECTORY, BASE, ISSUES_REPO, GITHUB_REPOSITORY, GH_TOKEN,
# RUNNER_TEMP, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY, and NOW, which the
# tests set to an ISO 8601 time.

set -euo pipefail
export LC_ALL=C

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

now=${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/npm-audit.XXXXXX")
output=${GITHUB_OUTPUT:-/dev/null}
summary=${GITHUB_STEP_SUMMARY:-/dev/null}

dir=$(jq -rn -L "$here" --arg dir "${DIRECTORY:-.}" 'include "npm-audit"; $dir | normalise_dir')
lockfile="${dir:+$dir/}package-lock.json"
npmrc="${dir:+$dir/}.npmrc"

failed=0
npmrc_error=""

window=0
if [ -f .npmrc ]; then
  window=$(npmrc_window < .npmrc)
  if [ -n "$(npmrc_values min-release-age-exclude < .npmrc)" ]; then
    npmrc_error="The file $npmrc sets min-release-age-exclude. That lets every later release of the packages it names skip the min-release-age. Remove the setting, and take a fix early on the command line instead, with npm update <package> --min-release-age-exclude=<package>."
    echo "::error::$npmrc_error"
    failed=1
  fi
fi

npm audit --package-lock-only --json > "$work/audit.json" || true
if ! audit_ok "$work/audit.json"; then
  cat "$work/audit.json"
  message=$(audit_error "$work/audit.json")
  echo "::error::The audit of $lockfile failed${message:+: $message}"
  exit 1
fi

jq -L "$here" --slurpfile lock package-lock.json \
  'include "npm-audit"; findings($lock[0])' "$work/audit.json" > "$work/findings.json"

# The findings of the base branch, as {"<id> <package>": true}, or null
# outside a pull request.
echo null > "$work/base.json"
if jq -e 'length > 0' "$work/findings.json" > /dev/null && [ -n "${BASE:-}" ]; then
  mkdir "$work/base"
  if gh api -H 'Accept: application/vnd.github.raw' \
    "repos/$GITHUB_REPOSITORY/contents/$lockfile?ref=$BASE" \
    > "$work/base/package-lock.json" 2> "$work/base.err"; then
    npm audit --package-lock-only --json --prefix "$work/base" \
      > "$work/base/audit.json" || true
    if audit_ok "$work/base/audit.json"; then
      jq -L "$here" --slurpfile lock "$work/base/package-lock.json" '
        include "npm-audit";
        [findings($lock[0])[] | {"\(.id) \(.package)": true}] | add // {}' \
        "$work/base/audit.json" > "$work/base.json"
    else
      message=$(audit_error "$work/base/audit.json")
      echo "::warning::The audit of $lockfile on the base branch failed${message:+: $message}. So the check counts every advisory as one that this pull request brings in."
      echo '{}' > "$work/base.json"
    fi
  else
    reason=$(tr '\n' ' ' < "$work/base.err" | sed 's/ *$//')
    echo "::warning::Could not download $lockfile of the base branch, at $BASE: $reason. So the check counts every advisory as one that this pull request brings in."
    echo '{}' > "$work/base.json"
  fi
fi

# The advisories to skip, and the first fixed versions and their publish
# times for the advisories that the base branch holds too.
# The check reads them only where it has a finding that needs them.
echo '{}' > "$work/skip.json"
echo '{}' > "$work/fixes.json"
echo '{}' > "$work/times.json"
if jq -e 'any(.[]; .compromised | not)' "$work/findings.json" > /dev/null; then
  if issues=$(read_issues); then
    skipped_advisories <<< "$issues" > "$work/skip.json"
  else
    echo "::warning::Could not read the issues of $ISSUES_REPO, so the check skips no advisory."
  fi
  pending=$(jq -r --slurpfile base "$work/base.json" --slurpfile skip "$work/skip.json" '
    .[] | select(.compromised | not) | select($skip[0][.id] == null) |
    select($base[0] == null or $base[0]["\(.id) \(.package)"] != null) |
    "\(.id) \(.package)"' "$work/findings.json")
  if [ -n "$pending" ]; then
    mapfile -t ids < <(cut -d ' ' -f 1 <<< "$pending" | sort -u)
    mapfile -t packages < <(cut -d ' ' -f 2 <<< "$pending" | sort -u)
    read_fixes "${ids[@]}" > "$work/fixes.json"
    read_times "${packages[@]}" > "$work/times.json"
  fi
fi

jq -L "$here" \
  --argjson window "$window" --arg now "$now" \
  --slurpfile base "$work/base.json" --slurpfile skip "$work/skip.json" \
  --slurpfile fixes "$work/fixes.json" --slurpfile times "$work/times.json" '
  include "npm-audit";
  {window: $window, now: ($now | fromdateiso8601), base: $base[0],
   skip: $skip[0], fixes: $fixes[0], times: $times[0]} as $ctx |
  map(classify($ctx))' "$work/findings.json" > "$work/classified.json"

# The annotation of each finding, as a line of its level and its message.
annotate='
  include "npm-audit";
  def days: "\(.) day\(if . == 1 then "" else "s" end)";
  .[] |
  "the advisory \(.url), rated \(.severity)," as $advisory |
  held as $held |
  .fixed as $fixed |
  (if $window > 0
   then "passes the min-release-age of \($window | days) on \(.passes // 0 | utc_minute)"
   else "came out on \(.passes // 0 | utc_minute)" end) as $passes |
  if .status == "compromised" then
    "error\tThe lockfile holds \($held), a compromised release according to \(.url) (\(.title)). The job stops before npm ci installs it."
  elif .status == "new" then
    "error\tThis pull request brings \($held) into the lockfile, and \($advisory) affects it. The lockfile of the base branch holds no version that the advisory affects. If the base branch took a fix early, take it again, with \(.package | take_early)."
  elif .status == "skipped" then
    "notice\tThe check skips \($advisory) which affects \($held), because \($repo)#\(.issue) was closed as not planned."
  elif .status == "unknown" then
    "error\tThe lockfile holds \($held), which \($advisory) affects. The check could not read which version fixes it, or when that version was published."
  elif .status == "unfixed" then
    "error\tThe lockfile holds \($held), which \($advisory) affects, and no release fixes it. To skip the advisory, close its issue in \($repo) as not planned. The daily audit of blockr.ci opens that issue."
  elif .status == "takeable" then
    "error\tThe lockfile holds \($held), which \($advisory) affects. The first fixed version, \($fixed), \($passes | sub("^passes"; "passed")). Run npm update \(.package), and commit the lockfile."
  else
    "warning\tThe lockfile holds \($held), which \($advisory) affects. The first fixed version, \($fixed), \($passes). Until then the check warns, and from then on it fails. To take the fix now, run \(.package | take_early), and commit the lockfile."
  end'

while IFS=$'\t' read -r level message; do
  echo "::$level::$message"
done < <(jq -r -L "$here" --argjson window "$window" --arg repo "${ISSUES_REPO:-}" \
  "$annotate" "$work/classified.json")

if jq -e -L "$here" 'include "npm-audit"; any(.[]; .status != "compromised" and fails)' \
  "$work/classified.json" > /dev/null; then
  failed=1
fi

# A row of the summary table for each finding.
rows='
  include "npm-audit";
  .[] |
  "| \(.package) | \(.version // "") | [\(.id)](\(.url)) \(.title | cell) | \(.severity) | \(.fixed // "None") | \(result($repo) | cell) |"'

{
  echo "## Audit of the npm dependencies in $lockfile"
  echo
  if [ -n "$npmrc_error" ]; then
    echo "$npmrc_error"
    echo
  fi
  if jq -e 'length > 0' "$work/classified.json" > /dev/null; then
    echo "| Package | Version | Advisory | Severity | First fixed version | Result |"
    echo "| --- | --- | --- | --- | --- | --- |"
    jq -r -L "$here" --arg repo "${ISSUES_REPO:-}" "$rows" "$work/classified.json"
  else
    echo "No version in the lockfile has an advisory of high or critical severity, or one of a compromised release."
  fi
} >> "$summary"

if [ "$failed" -eq 1 ]; then
  echo "failed=true" >> "$output"
fi

if jq -e 'any(.[]; .status == "compromised")' "$work/classified.json" > /dev/null; then
  exit 1
fi
