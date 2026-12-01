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
# Each lockfile gets the check of a pull request
# (.github/actions/npm-audit/npm-audit.sh), with the .npmrc beside it and
# without a base branch.
# It runs on the lockfile alone, without the package.json beside it,
# since npm ci installs what the lockfile names.
# The run fails where the check fails a pull request, so not on an
# advisory whose fix is younger than the min-release-age.
# A lockfile that cannot be downloaded or audited fails the run as well.
#
# The issue of an advisory lists the lockfiles that hold it.
# The audit opens the issue, updates it each day, and reopens it when the
# advisory comes back.
# It closes the issue once no lockfile holds the advisory, but not while a
# lockfile cannot be audited, whose advisories would look gone.
# An issue closed as not planned makes the check skip its advisory, so the
# audit leaves it alone.
# With UPDATE_ISSUES other than true, the audit writes no issue, and the
# summary lists what it would write.
#
# Env vars: ORG, BRANCHES, ISSUES_REPO, UPDATE_ISSUES, RUNNER_TEMP,
# GITHUB_STEP_SUMMARY

set -euo pipefail
export LC_ALL=C

check="$(cd "$(dirname "${BASH_SOURCE[0]}")/../actions/npm-audit" && pwd)/npm-audit.sh"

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
  .data.organization.repositories.nodes[] |
  select(.isArchived | not) |
  .nameWithOwner as $repo |
  .object.entries[]?.object.text // empty |
  split("\n")[] |
  capture($setting).dir |
  sub("^(\\./)+"; "") | sub("/+$"; "") |
  (if . == "." or . == "" then "" else "\(.)/" end) as $dir |
  "\($repo) \($branch) \($dir)package-lock.json"'

# Prints the issue of each advisory that the check found and did not skip,
# as {id, title, body}.
issue_of='
  map(select(.status != "skipped")) | group_by(.id)[] |
  .[0] as $a | ([.[].package] | unique) as $packages |
  {id: $a.id,
   title: "Advisory \($a.id) in \($packages | map("`\(.)`") | join(", ")), rated \($a.severity)",
   body: ([
     "The advisory [\($a.id)](\($a.url)), “\($a.title)”, affects these lockfiles.",
     "",
     "| Repository | Branch | Lockfile | Package | Versions | First fixed version | Passes the `min-release-age` |",
     "| --- | --- | --- | --- | --- | --- | --- |",
     (.[] | "| \(.repo) | \(.branch) | \(.path) | \(.package) | \(.versions) | \(.fixed) | \(.passes) |"),
     "",
     (if any(.[]; .compromised) then
       "The advisory marks a compromised release, which the check of a pull request stops before `npm ci` installs it. No issue can skip it."
     else
       "To take the fix before it passes the `min-release-age`, run this in the directory of the lockfile, and commit the lockfile:",
       "",
       "```sh",
       ($packages[] | "npm update \(.) --min-release-age-exclude=\(.)"),
       "```",
       "",
       "To have the check of a pull request skip the advisory, close this issue as not planned, with the reason in a comment. Reopening the issue undoes that."
     end),
     "",
     "The daily audit of blockr.ci updates this issue, and closes it once no lockfile holds the advisory."
   ] | join("\n"))}'

lockfiles=""
for branch in $BRANCHES; do
  reply=$(gh api graphql --paginate -F org="$ORG" \
    -f expression="refs/heads/$branch:.github/workflows" -f query="$query")
  lockfiles+=$(jq -r --arg branch "$branch" --arg setting "$setting" \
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
actions=()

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
  gh api -H 'Accept: application/vnd.github.raw' \
    "repos/$repo/contents/${path%package-lock.json}.npmrc?ref=$branch" \
    > "$dir/.npmrc" 2> /dev/null || rm "$dir/.npmrc"

  status=0
  (cd "$dir" && BASE="" GITHUB_OUTPUT="$dir/output" FINDINGS="$dir/findings.json" \
    bash "$check") || status=$?
  echo "::endgroup::"

  if [ ! -f "$dir/findings.json" ]; then
    echo "::error::The audit of $path of $repo@$branch failed."
    results+=("| $repo | $branch | $path | Audit failed |")
    failed=1
    errors=1
    continue
  fi
  if [ "$status" -ne 0 ] || grep -qs failed=true "$dir/output"; then
    failed=1
  fi

  count=$(jq -r 'length | if . == 0 then "no advisory" elif . == 1 then "1 advisory"
    else "\(.) advisories" end' "$dir/findings.json")
  results+=("| $repo | $branch | $path | $count |")
  jq -c --arg repo "$repo" --arg branch "$branch" --arg path "$path" \
    '.[] | . + {$repo, $branch, $path}' "$dir/findings.json" >> "$work/findings.jsonl"
done

# Opens, updates or closes an issue with gh api, and lists that in the
# summary.
# With UPDATE_ISSUES other than true, it only lists what it would do.
declare -A past=([open]=Opened [update]=Updated [close]=Closed)
write() {
  local verb=$1 object=$2
  shift 2
  if [ "${UPDATE_ISSUES:-}" != true ]; then
    actions+=("- Would $verb $object.")
  elif gh api "$@" > /dev/null; then
    actions+=("- ${past[$verb]} $object.")
  else
    echo "::error::Could not $verb $object in $ISSUES_REPO."
    actions+=("- Could not $verb $object.")
    failed=1
  fi
}

# The issue of an advisory is the oldest one that names it in its title.
if ! gh api --paginate "repos/$ISSUES_REPO/issues?labels=npm-audit&state=all&per_page=100" \
  > "$work/issues.json"; then
  echo "::error::Could not read the issues of $ISSUES_REPO, so the audit writes no issue."
  failed=1
else
  issues=$(jq -s 'add // [] | map(select(.pull_request == null))' "$work/issues.json")
  wanted=$(jq -s "[$issue_of]" "$work/findings.jsonl")
  if [ "${UPDATE_ISSUES:-}" = true ]; then
    gh api "repos/$ISSUES_REPO/labels" -f name=npm-audit -f color=b60205 > /dev/null 2>&1 || true
  fi
  while IFS= read -r issue; do
    id=$(jq -r .id <<< "$issue")
    fields=(-f title="$(jq -r .title <<< "$issue")" -f body="$(jq -r .body <<< "$issue")")
    number=$(jq -r --arg id "$id" \
      'map(select(.title | contains($id))) | min_by(.number) // empty | .number' <<< "$issues")
    if [ -z "$number" ]; then
      write open "an issue for $id" "repos/$ISSUES_REPO/issues" "${fields[@]}" -f 'labels[]=npm-audit'
    else
      write update "#$number, the issue of $id" -X PATCH "repos/$ISSUES_REPO/issues/$number" \
        "${fields[@]}" -f state=open
    fi
  done < <(jq -c '.[]' <<< "$wanted")
  if [ "$errors" -eq 0 ]; then
    while read -r number id; do
      write close "#$number, the issue of $id" -X PATCH "repos/$ISSUES_REPO/issues/$number" \
        -f state=closed -f state_reason=completed
    done < <(jq -r --argjson wanted "$wanted" '
      .[] | select(.state == "open") |
      (.title | capture("(?<id>GHSA(-[0-9a-z]{4}){3})").id) as $id |
      select(all($wanted[]; .id != $id)) | "\(.number) \($id)"' <<< "$issues")
  fi
fi

{
  echo "## Audit of the lockfiles of the typescript job's callers"
  echo
  echo "| Repository | Branch | Lockfile | Result |"
  echo "| --- | --- | --- | --- |"
  printf '%s\n' "${results[@]}"
  echo
  if [ "${#actions[@]}" -gt 0 ]; then
    echo "### Issues in $ISSUES_REPO"
    echo
    if [ "${UPDATE_ISSUES:-}" != true ]; then
      echo "The audit writes no issue on a pull request."
      echo
    fi
    printf '%s\n' "${actions[@]}"
  fi
} >> "$GITHUB_STEP_SUMMARY"

exit "$failed"
