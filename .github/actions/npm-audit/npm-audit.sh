#!/usr/bin/env bash
# Audits the lockfile in the working directory before npm ci installs it,
# for the npm-audit action.
#
# Of what `npm audit --package-lock-only` finds, the check takes each
# advisory rated high or critical, and each of a compromised release,
# which carries CWE-506 whatever its severity.
# A compromised release fails the step, so that npm ci does not run.
# Any other advisory lets npm ci run, and sets the output failed, which
# fails the job at its last step, where the lockfile of the base branch
# lacks it, where no release fixes it, or where its first fixed version
# passed the min-release-age of the .npmrc.
# Until then npm does not install the fix, so the advisory only warns.
# Outside a pull request, the base branch counts as holding every
# advisory.
# An advisory whose issue in ISSUES_REPO is closed as not planned is
# skipped.
# The daily audit (.github/audit/audit.sh) opens those issues, from the
# findings that this check writes to FINDINGS.
# A min-release-age-exclude in the .npmrc sets failed too: it names a
# whole package, so it lets every later release skip the min-release-age.
#
# Env vars: BASE, GITHUB_REPOSITORY, GITHUB_WORKSPACE, GH_TOKEN,
# ISSUES_REPO, GITHUB_OUTPUT, FINDINGS, and NOW, which the tests set.

set -euo pipefail

issues_repo=${ISSUES_REPO:-BristolMyersSquibb/blockr.ci}
now=$(date -u -d "${NOW:-now}" +%s)
work=$(mktemp -d)
failed=false
stop=false

window=0
if [ -f .npmrc ]; then
  window=$(sed -nE 's/^[[:space:]]*min-release-age[[:space:]]*=[[:space:]]*([0-9.]+)[[:space:]]*$/\1/p' .npmrc | tail -n 1)
  window=${window:-0}
  if grep -Eq '^[[:space:]]*min-release-age-exclude' .npmrc; then
    echo "::error::The .npmrc sets min-release-age-exclude, which lets every later release of a package skip the min-release-age. Take a fix early on the command line instead, with npm update <package> --min-release-age-exclude=<package>."
    failed=true
  fi
fi

# Prints each advisory that the check takes in the lockfile of a
# directory, one JSON object per line.
# The versions are those of the package in the lockfile.
# A package that npm flags only through a dependency is left out, since
# the finding of that dependency names the advisory.
audit() {
  npm audit --package-lock-only --json --prefix "$1" > "$work/audit.json" || true
  jq -e '.vulnerabilities | type == "object"' "$work/audit.json" > /dev/null 2>&1 || return 1
  jq -c --slurpfile lock "$1/package-lock.json" '
    .vulnerabilities[] | .name as $package |
    ([.nodes[] as $node | $lock[0].packages[$node].version // empty] | unique | join(", ")) as $versions |
    .via[] | objects |
    ((.cwe // []) | index("CWE-506") != null) as $compromised |
    select($compromised or .severity == "high" or .severity == "critical") |
    {id: (.url | sub(".*/"; "")), url, title: (.title // ""), severity,
     range: (.range // ""), package: $package,
     versions: $versions, compromised: $compromised}' "$work/audit.json"
}

# Prints the first fixed version of a package for an advisory, when it
# passes the min-release-age in seconds since the epoch, and that time.
# The GitHub advisory database names a first patched version for each
# range that the advisory affects, and the finding names the range that
# holds the lockfile's version. That range picks the version, with the
# spaces and commas of GitHub's ">= 8.0.0, < 8.23.0" dropped.
# Prints nothing where no release fixes the advisory, and fails where it
# cannot read the advisory or the publish times.
first_fix() {
  local patched
  patched=$(gh api "advisories/$1" | jq -c --arg package "$2" --arg range "$3" \
    '[.vulnerabilities[] |
      select(.package.name == $package and
        (.vulnerable_version_range | gsub("[ ,]"; "")) == $range) |
      .first_patched_version // empty]') ||
    return 1
  [ "$patched" != "[]" ] || return 0
  npm view "$2" time --json | jq -r --argjson patched "$patched" --argjson window "$window" '
    [$patched[] as $version | select(.[$version]) |
      {$version, passes: ((.[$version] | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) + $window * 86400 | floor)}] |
    min_by(.passes) // empty |
    "\(.version) \(.passes) \((.passes / 60 | ceil) * 60 | strftime("%Y-%m-%d %H:%M UTC"))"'
}

if ! findings=$(audit "$PWD"); then
  cat "$work/audit.json"
  message=$(jq -r '.message // empty' "$work/audit.json" 2> /dev/null || true)
  echo "::error::The audit of the lockfile failed${message:+: $message}"
  exit 1
fi

# The advisories of the base branch, as lines "<id> <package>".
base=""
if [ -n "${BASE:-}" ] && [ -n "$findings" ]; then
  mkdir "$work/base"
  lockfile=$(realpath --relative-to="$GITHUB_WORKSPACE" package-lock.json)
  if ! gh api -H 'Accept: application/vnd.github.raw' \
    "repos/$GITHUB_REPOSITORY/contents/$lockfile?ref=$BASE" > "$work/base/package-lock.json" ||
    ! base=$(audit "$work/base" | jq -r '"\(.id) \(.package)"'); then
    echo "::warning::Could not audit the lockfile of the base branch, so every advisory counts as one that this pull request brings in."
    base=""
  fi
fi

# The issues closed as not planned, as lines "<number> <title>", where the
# title names the advisory.
skipped=""
if [ -n "$findings" ] &&
  ! skipped=$(gh api --paginate "repos/$issues_repo/issues?labels=npm-audit&state=closed&per_page=100" \
    --jq '.[] | select(.state_reason == "not_planned") | "\(.number) \(.title)"'); then
  echo "::warning::Could not read the issues of $issues_repo, so the check skips no advisory."
  skipped=""
fi

records=()
while IFS= read -r finding; do
  [ -n "$finding" ] || continue
  eval "$(jq -r '@sh "id=\(.id) url=\(.url) severity=\(.severity) range=\(.range) package=\(.package) versions=\(.versions) compromised=\(.compromised)"' <<< "$finding")"
  about="The advisory $id, rated $severity, affects $package $range, and the lockfile holds $versions: $url."
  issue=$(awk -v id="$id" 'index($0, id) { print $1; exit }' <<< "$skipped")
  fixed="" date=""
  if [ "$compromised" = true ]; then
    status=compromised
    echo "::error::$about It marks a compromised release, so the job stops before npm ci installs it."
  elif [ -n "$issue" ]; then
    status=skipped
    echo "::notice::$about The check skips it, since $issues_repo#$issue is closed as not planned."
  elif [ -n "${BASE:-}" ] && ! grep -qxF "$id $package" <<< "$base"; then
    status=new
    echo "::error::$about The lockfile of the base branch holds no version that it affects, so this pull request brings it in. If the base branch took a fix early, take it again, with npm update $package --min-release-age-exclude=$package."
  elif ! fix=$(first_fix "$id" "$package" "$range"); then
    status=unknown
    echo "::error::$about The check could not read which version fixes it, or when that version was published."
  elif [ -z "$fix" ]; then
    status=unfixed
    echo "::error::$about No release fixes it. To skip it, close its issue in $issues_repo as not planned."
  else
    read -r fixed passes date <<< "$fix"
    if [ "$passes" -le "$now" ]; then
      status=takeable
      echo "::error::$about Its first fixed version, $fixed, passed the min-release-age on $date. Run npm update $package, and commit the lockfile."
    else
      status=waiting
      echo "::warning::$about Its first fixed version, $fixed, passes the min-release-age on $date, and the check fails from then on. To take the fix now, run npm update $package --min-release-age-exclude=$package, and commit the lockfile."
    fi
  fi
  case $status in
    compromised) stop=true ;;
    skipped | waiting) ;;
    *) failed=true ;;
  esac
  records+=("$(jq -c --arg status "$status" --arg fixed "$fixed" --arg passes "$date" \
    '. + {$status, $fixed, $passes}' <<< "$finding")")
done <<< "$findings"

if [ -n "${FINDINGS:-}" ]; then
  printf '%s\n' "${records[@]}" | jq -s . > "$FINDINGS"
fi
if $failed; then
  echo "failed=true" >> "${GITHUB_OUTPUT:-/dev/null}"
fi
if $stop; then
  exit 1
fi
