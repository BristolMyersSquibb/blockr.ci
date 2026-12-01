#!/usr/bin/env bash
# Audits the lockfiles of the callers of the typescript job of ci.yaml,
# for audit.yaml, and keeps one issue per advisory in ISSUES_REPO.
#
# A caller is a public repo of ORG with a workflow on one of BRANCHES that
# sets typescript-dir, the input that turns the typescript job on.
# One GraphQL query per branch reads the workflows of every public repo.
# It asks for the directory with object(expression:), which is null where
# the branch or the directory is missing.
# The file(path:) field that packages.sh uses raises an error there
# instead, and gh fails on it.
# Archived repos run no CI, so they are left out.
# The lockfile of a caller is the package-lock.json in its typescript-dir,
# which the typescript job installs with npm ci.
# Finding no caller is an error, so that a broken query does not pass for
# a clean audit.
#
# Each lockfile gets `npm audit --package-lock-only`, as in the check of
# a pull request (.github/actions/npm-audit), and the .npmrc beside it
# gives the min-release-age.
# The audit checks the lockfile against the advisories that the npm
# registry serves, and installs nothing.
# It runs on the lockfile alone, without the package.json beside it,
# since npm ci installs what the lockfile names.
# The exit status of npm says only that it found an advisory or failed, so
# its JSON report tells the two apart.
# The audit judges each advisory rated high or critical, and each of a
# compromised release, as the check of a pull request judges one that
# the base branch holds too.
# The job summary lists each with the repo, the branch, the package and
# its version, and what the check of a pull request does about it.
# The version comes from the lockfile, at each path where the package is
# installed.
# A package that is flagged only through a dependency gets no row of its
# own, since the row of that dependency names the advisory.
#
# The run fails where that check fails a pull request: on a compromised
# release, on an advisory whose first fixed version passed the
# min-release-age, and on one that no release fixes.
# An advisory whose first fixed version is younger than the
# min-release-age leaves the run green, as its issue tracks it.
# A lockfile that cannot be downloaded or audited fails the run as well.
#
# The issue of an advisory lists the lockfiles that hold a version it
# affects, the first fixed version, and the command that takes the fix
# early.
# The audit opens the issue, updates it each day, and closes it as
# completed once no lockfile holds an affected version.
# It reopens the issue when the advisory comes back.
# An issue closed as not planned makes the check of a pull request and
# this audit skip its advisory, and the audit leaves it alone.
# A compromised release is never skipped, so the audit reopens its issue.
# With UPDATE_ISSUES other than true, the audit writes no issue, and the
# summary lists what it would do.
#
# Env vars: ORG, BRANCHES, ISSUES_REPO, UPDATE_ISSUES, RUNNER_TEMP,
# GITHUB_STEP_SUMMARY, and NOW, which the tests set to an ISO 8601 time.

set -euo pipefail
export LC_ALL=C

lib=$(cd "$(dirname "${BASH_SOURCE[0]}")/../actions/npm-audit" && pwd)
# shellcheck source=../actions/npm-audit/lib.sh
source "$lib/lib.sh"

now=${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}

query='
query($org: String!, $expression: String!, $endCursor: String) {
  organization(login: $org) {
    repositories(first: 100, after: $endCursor, privacy: PUBLIC) {
      pageInfo { hasNextPage endCursor }
      nodes {
        nameWithOwner
        isArchived
        object(expression: $expression) {
          ... on Tree { entries { object { ... on Blob { text } } } }
        }
      }
    }
  }
}'

# A line that sets typescript-dir, and not one inside a comment.
setting="^[[:space:]]*typescript-dir:[[:space:]]*[\"']?(?<dir>[^\"'#[:space:]]+)"

# Prints the repo, the branch and the path of each lockfile, one per line.
find_lockfiles='
  include "npm-audit";
  .data.organization.repositories.nodes[] |
  select(.isArchived | not) |
  .nameWithOwner as $repo |
  .object.entries[]?.object.text // empty |
  split("\n")[] |
  capture($setting).dir | normalise_dir |
  (if . == "" then "" else "\(.)/" end) as $dir |
  "\($repo) \($branch) \($dir)package-lock.json"'

# Prints how many vulnerable packages npm counts at each severity.
count_by_severity='
  .metadata.vulnerabilities as $n |
  [("critical", "high", "moderate", "low", "info") |
    select(($n[.] // 0) > 0) | "\($n[.]) \(.)"] |
  if length == 0 then "no advisory" else join(", ") end'

lockfiles=""
for branch in $BRANCHES; do
  reply=$(gh api graphql --paginate -F org="$ORG" \
    -f expression="refs/heads/$branch:.github/workflows" -f query="$query")
  lockfiles+=$(jq -r -L "$lib" --arg branch "$branch" --arg setting "$setting" \
    "$find_lockfiles" <<< "$reply")
  lockfiles+=$'\n'
done
lockfiles=$(sed '/^$/d' <<< "$lockfiles" | sort -u)

if [ -z "$lockfiles" ]; then
  echo "::error::Found no public repo of $ORG with a workflow on ${BRANCHES// / or } that sets typescript-dir."
  exit 1
fi

echo "Auditing these lockfiles:"
echo "$lockfiles"

mapfile -t lockfiles <<< "$lockfiles"

work=$(mktemp -d "$RUNNER_TEMP/audit.XXXXXX")
: > "$work/findings.jsonl"

failed=0
errors=0
results=()

for lockfile in "${lockfiles[@]}"; do
  read -r repo branch path <<< "$lockfile"
  echo "::group::$repo@$branch: $path"
  dir=$(mktemp -d "$RUNNER_TEMP/audit.XXXXXX")

  if ! gh api -H 'Accept: application/vnd.github.raw' \
    "repos/$repo/contents/$path?ref=$branch" > "$dir/package-lock.json"; then
    echo "::endgroup::"
    echo "::error::Could not download $path of $repo@$branch."
    results+=("| $repo | $branch | $path | Download failed |")
    failed=1
    errors=1
    continue
  fi

  # A repo without an .npmrc there sets no min-release-age.
  npmrc="${path%package-lock.json}.npmrc"
  window=0
  if gh api -H 'Accept: application/vnd.github.raw' \
    "repos/$repo/contents/$npmrc?ref=$branch" > "$dir/npmrc" 2> /dev/null; then
    window=$(npmrc_window < "$dir/npmrc")
  fi

  npm audit --package-lock-only --json --prefix "$dir" \
    > "$dir/audit.json" || true

  if ! audit_ok "$dir/audit.json"; then
    cat "$dir/audit.json"
    message=$(audit_error "$dir/audit.json")
    echo "::endgroup::"
    echo "::error::The audit of $path of $repo@$branch failed${message:+: $message}"
    results+=("| $repo | $branch | $path | Audit failed |")
    failed=1
    errors=1
    continue
  fi

  count=$(jq -r "$count_by_severity" "$dir/audit.json")
  echo "$count"
  results+=("| $repo | $branch | $path | $count |")

  jq -c -L "$lib" --slurpfile lock "$dir/package-lock.json" \
    --arg repo "$repo" --arg branch "$branch" --arg path "$path" \
    --argjson window "$window" '
    include "npm-audit";
    findings($lock[0])[] |
    . + {repo: $repo, branch: $branch, path: $path, window: $window}' \
    "$dir/audit.json" >> "$work/findings.jsonl"
  echo "::endgroup::"
done

jq -s . "$work/findings.jsonl" > "$work/findings.json"

# The issues of the advisories, the advisories to skip, and the first
# fixed versions and their publish times.
echo '[]' > "$work/issues.json"
echo '{}' > "$work/skip.json"
echo '{}' > "$work/fixes.json"
echo '{}' > "$work/times.json"
issues_read=1
if read_issues > "$work/issues.json"; then
  skipped_advisories < "$work/issues.json" > "$work/skip.json"
else
  echo "::error::Could not read the issues of $ISSUES_REPO, so the audit skips no advisory, and writes no issue."
  echo '[]' > "$work/issues.json"
  issues_read=0
  failed=1
fi
mapfile -t ids < <(jq -r '.[].id' "$work/findings.json" | sort -u)
mapfile -t packages < <(jq -r '.[].package' "$work/findings.json" | sort -u)
if [ "${#ids[@]}" -gt 0 ]; then
  read_fixes "${ids[@]}" > "$work/fixes.json"
  read_times "${packages[@]}" > "$work/times.json"
fi

jq -L "$lib" --arg now "$now" \
  --slurpfile skip "$work/skip.json" --slurpfile fixes "$work/fixes.json" \
  --slurpfile times "$work/times.json" '
  include "npm-audit";
  map(classify({window: .window, now: ($now | fromdateiso8601), base: null,
    skip: $skip[0], fixes: $fixes[0], times: $times[0]}))' \
  "$work/findings.json" > "$work/classified.json"

# A row of the summary table for each finding.
list_findings='
  include "npm-audit";
  .[] |
  "| \(.repo) | \(.branch) | \(.package) | \(.version // "") | \(.severity) | [\(.id)](\(.url)) \(.title | cell) | \(.fixed // "None") | \(result($repo) | cell) |"'

found=$(jq -r -L "$lib" --arg repo "$ISSUES_REPO" "$list_findings" "$work/classified.json")
if [ -n "$found" ]; then
  echo "$found"
fi

# An error for each lockfile with an advisory that fails the check of a
# pull request.
failing=$(jq -r -L "$lib" '
  include "npm-audit";
  [.[] | select(fails)] | group_by([.repo, .branch, .path])[] |
  "The lockfile \(.[0].path) of \(.[0].repo)@\(.[0].branch) holds versions with \([.[].id] | unique | length) advisories that fail the check of a pull request."' \
  "$work/classified.json")
if [ -n "$failing" ]; then
  while IFS= read -r message; do
    echo "::error::$message"
  done <<< "$failing"
  failed=1
fi

# What to do about each issue: open, update, reopen or close it.
# The issue of an advisory is the oldest one that names it.
# An issue closed as not planned stays closed, unless it is of a
# compromised release.
# Where a lockfile could not be downloaded or audited, $close is false.
# An advisory in that lockfile may then look gone, so no issue is closed.
plan='
  include "npm-audit";
  ($issues[0] | group_by(.id) | map({(.[0].id): .[0]}) | add // {}) as $by_id |
  [group_by(.id)[] | issue($repo)] as $wanted |
  ($wanted | map({(.id): true}) | add // {}) as $current |
  ($wanted[] |
    $by_id[.id] as $old |
    if $old == null then . + {action: "open"}
    elif $old.state == "closed" and $old.reason == "not_planned" and (.compromised | not) then empty
    elif $old.state == "closed" then . + {action: "reopen", number: $old.number}
    elif $old.title != .title or $old.body != .body then . + {action: "update", number: $old.number}
    else empty
    end),
  ($by_id[] | select($close and .state == "open" and $current[.id] == null) |
    {action: "close", id, number})'

ensure_label() {
  if ! gh api "repos/$ISSUES_REPO/labels/npm-audit" > /dev/null 2>&1; then
    gh api "repos/$ISSUES_REPO/labels" -f name=npm-audit -f color=b60205 \
      -f description="An npm advisory that the daily audit found in a lockfile" > /dev/null
  fi
}

# Writes the issue of an action of the plan, and prints a line for the
# summary.
write_issue() {
  local action=$1 id=$2 number=$3 payload=$4
  case "$action" in
    open)
      ensure_label &&
        number=$(jq '{title, body, labels: ["npm-audit"]}' <<< "$payload" |
          gh api "repos/$ISSUES_REPO/issues" --input - | jq -r .number) &&
        echo "- Opened #$number for $id."
      ;;
    update)
      jq '{title, body}' <<< "$payload" |
        gh api -X PATCH "repos/$ISSUES_REPO/issues/$number" --input - > /dev/null &&
        echo "- Updated #$number for $id."
      ;;
    reopen)
      jq -n '{body: "A lockfile holds a version that the advisory affects again, so the daily audit reopens this issue."}' |
        gh api "repos/$ISSUES_REPO/issues/$number/comments" --input - > /dev/null &&
        jq '{title, body, state: "open"}' <<< "$payload" |
        gh api -X PATCH "repos/$ISSUES_REPO/issues/$number" --input - > /dev/null &&
        echo "- Reopened #$number for $id."
      ;;
    close)
      jq -n '{body: "No lockfile holds a version that the advisory affects any more, so the daily audit closes this issue."}' |
        gh api "repos/$ISSUES_REPO/issues/$number/comments" --input - > /dev/null &&
        jq -n '{state: "closed", state_reason: "completed"}' |
        gh api -X PATCH "repos/$ISSUES_REPO/issues/$number" --input - > /dev/null &&
        echo "- Closed #$number for $id."
      ;;
  esac
}

# The action of the plan, as the summary names it.
describe() {
  local action=$1 id=$2 number=$3
  if [ "$action" = open ]; then
    echo "open an issue for $id"
  else
    echo "$action #$number, the issue of $id"
  fi
}

actions=()
if [ "$issues_read" -eq 1 ]; then
  close=$([ "$errors" -eq 0 ] && echo true || echo false)
  while IFS= read -r payload; do
    action=$(jq -r .action <<< "$payload")
    id=$(jq -r .id <<< "$payload")
    number=$(jq -r '.number // empty' <<< "$payload")
    if [ "${UPDATE_ISSUES:-}" != true ]; then
      actions+=("- Would $(describe "$action" "$id" "$number").")
    elif line=$(write_issue "$action" "$id" "$number" "$payload"); then
      actions+=("$line")
    else
      echo "::error::Could not $(describe "$action" "$id" "$number") in $ISSUES_REPO."
      actions+=("- Could not $(describe "$action" "$id" "$number").")
      failed=1
    fi
  done < <(jq -c -L "$lib" --arg repo "$ISSUES_REPO" --argjson close "$close" \
    --slurpfile issues "$work/issues.json" "$plan" "$work/classified.json")
  if [ "$errors" -ne 0 ]; then
    actions+=("- Closed no issue, since a lockfile could not be downloaded or audited.")
  fi
fi

{
  echo "## Audit of the lockfiles of the typescript job's callers"
  echo
  echo "| Repository | Branch | Lockfile | Result |"
  echo "| --- | --- | --- | --- |"
  printf '%s\n' "${results[@]}"
  echo
  if [ -n "$found" ]; then
    echo "### Advisories of high or critical severity, and of compromised releases"
    echo
    echo "| Repository | Branch | Package | Version | Severity | Advisory | First fixed version | Check of a pull request |"
    echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
    echo "$found"
  elif [ "$errors" -eq 0 ]; then
    echo "No version in these lockfiles has an advisory of high or critical severity, or one of a compromised release."
  fi
  if [ "${#actions[@]}" -gt 0 ]; then
    echo
    echo "### Issues in $ISSUES_REPO"
    echo
    printf '%s\n' "${actions[@]}"
  fi
} >> "$GITHUB_STEP_SUMMARY"

exit "$failed"
