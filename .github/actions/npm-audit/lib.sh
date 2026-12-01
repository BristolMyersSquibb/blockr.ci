# Shell functions that the check of a lockfile (npm-audit.sh) and the
# daily audit (.github/audit/audit.sh) share.
# Each script sources this file.

# Prints the values that the .npmrc on stdin gives a key, one per line.
# A line such as `key = value` or `key[] = value` sets the key, and one
# that starts with # or ; is a comment.
npmrc_values() {
  local key=$1
  sed -nE "s/^[[:space:]]*${key}(\[\])?[[:space:]]*=[[:space:]]*//p" |
    sed -E -e 's/[[:space:]]+$//' -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\1/"
}

# Prints the min-release-age that the .npmrc on stdin sets, in days, and
# 0 where it sets none.
# Where it sets the key more than once, npm takes the last value.
npmrc_window() {
  local value
  value=$(npmrc_values min-release-age | tail -n 1)
  if [[ $value =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf '%s\n' "$value"
  else
    echo 0
  fi
}

# Whether a report of npm audit --json is one, rather than the error that
# npm prints when the audit fails.
audit_ok() {
  jq -e '.vulnerabilities | type == "object"' "$1" > /dev/null 2>&1
}

# Prints what npm says about an audit that failed.
audit_error() {
  jq -r '.message // .error.summary // empty' "$1" 2> /dev/null || true
}

# Prints the issues of ISSUES_REPO that carry the label npm-audit, as a
# JSON array of {number, state, reason, id, title, body}.
# The id is the advisory's, which the daily audit writes in a comment at
# the top of the body.
# An issue that someone opened by hand names it in its title instead.
read_issues() {
  local pages
  pages=$(gh api --paginate \
    "repos/$ISSUES_REPO/issues?labels=npm-audit&state=all&per_page=100") || return 1
  jq -s '
    [add // [] | .[] | select(.pull_request == null) |
      {number, state, reason: .state_reason, title, body: (.body // "")} |
      .id = ([(.body | capture("<!-- npm-audit: (?<id>[^ ]+) -->").id),
              (.title | capture("(?<id>GHSA(-[0-9a-z]{4}){3})").id)][0]) |
      select(.id != null)] |
    sort_by(.number)' <<< "$pages"
}

# Prints the advisories to skip, as {"<id>": <number of their issue>},
# from the issues that read_issues prints: those closed as not planned.
skipped_advisories() {
  jq '[.[] | select(.state == "closed" and .reason == "not_planned") |
    {(.id): .number}] | add // {}'
}

# Prints the first patched version of each advisory named as an argument,
# for each package of npm, from the GitHub advisory database:
# {"<id>": [{package, first_patched_version}]}.
# The report of npm audit does not give the version, and the advisory
# database of npm has none.
# An advisory that cannot be read is left out, with a warning.
read_fixes() {
  local id reply
  for id in "$@"; do
    if reply=$(gh api "advisories/$id"); then
      jq --arg id "$id" '{($id): [.vulnerabilities[]? |
        select(.package.ecosystem == "npm") |
        {package: .package.name, first_patched_version}]}' <<< "$reply"
    else
      echo "::warning::Could not read the advisory $id from the GitHub advisory database." >&2
    fi
  done | jq -s 'add // {}'
}

# Prints when each version of each package named as an argument was
# published, as npm view prints it: {"<package>": {"<version>": "<time>"}}.
# The report of npm audit does not account for the min-release-age, so
# the scripts compare these times with it themselves.
# A package that npm cannot look up is left out, with a warning.
read_times() {
  local package reply
  for package in "$@"; do
    if reply=$(npm view "$package" time --json 2> /dev/null) &&
      jq -e 'type == "object" and (has("error") | not)' <<< "$reply" > /dev/null 2>&1; then
      jq --arg package "$package" '{($package): .}' <<< "$reply"
    else
      echo "::warning::Could not read from the npm registry when the versions of $package were published." >&2
    fi
  done | jq -s 'add // {}'
}
