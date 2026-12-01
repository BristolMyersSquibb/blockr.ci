# Functions that the check of a lockfile (npm-audit.sh) and the daily
# audit (.github/audit/audit.sh) share.
# A script loads them with `jq -L <this directory> 'include "npm-audit"; …'`.

# A directory as a path relative to the root of the repository, without
# a leading ./ or a trailing slash, and the root as "".
def normalise_dir: sub("^(\\./)+"; "") | sub("/+$"; "") | if . == "." then "" else . end;

# The key that orders versions as semver does: by major, minor and patch,
# and a prerelease before its release.
# It is null for a version that it cannot read.
def version_key:
  [capture("^v?(?<major>[0-9]+)\\.(?<minor>[0-9]+)\\.(?<patch>[0-9]+)(-(?<pre>[0-9A-Za-z.-]+))?([+].*)?$") |
    [(.major, .minor, .patch | tonumber),
     if .pre == null then [1]
     else [0, (.pre | split(".") | map(if test("^[0-9]+$") then tonumber else . end))]
     end]][0];

# Whether a comparator such as ">=7.0.0" holds for the key of a version.
# It is null for a comparator that it cannot read.
def comparator_holds($key):
  (capture("^(?<op><=|>=|<|>|=)?(?<version>.+)$") | .op //= "=") as $c |
  ($c.version | version_key) as $bound |
  if $bound == null then null
  elif $c.op == "<" then $key < $bound
  elif $c.op == "<=" then $key <= $bound
  elif $c.op == ">" then $key > $bound
  elif $c.op == ">=" then $key >= $bound
  else $key == $bound
  end;

# Whether the version is in a range of an advisory.
# The report of npm audit writes the range as ">=7.0.0 <7.1.0", sets of
# comparators joined by "||".
# A range that this cannot read holds every version, so that a version
# it cannot place is still reported.
def satisfies($range):
  version_key as $key |
  [$range | gsub("(?<op>[<>]=?|=)\\s+"; "\(.op)") | split("||")[] |
    [splits("[\\s,]+") | select(length > 0)]] as $sets |
  if $key == null or any($sets[]; length == 0 or any(.[]; . == "*")) then true
  else
    [$sets[] | [.[] | comparator_holds($key)]] as $holds |
    if any($holds[][]; . == null) then true
    else any($holds[]; all(.[]; .))
    end
  end;

def severity_rank: {critical: 4, high: 3, moderate: 2, low: 1, info: 0}[.] // 0;

# The findings in a report of `npm audit --json`, one for each advisory
# and package: each advisory rated high or critical, and each that marks
# a release as compromised.
# The advisory of a compromised release carries CWE-506, Embedded
# Malicious Code, whatever its severity.
# $lock is the lockfile that npm audited.
# It gives the version at each path where npm found the package.
# Of those, a finding keeps the versions in the range of its advisory,
# since npm names the paths of every advisory of a package together.
# A package that npm flags only through a dependency is left out, since
# the finding of that dependency names the advisory.
def findings($lock):
  [.vulnerabilities // {} | .[] |
    .name as $package |
    [.nodes[]? as $node | $lock.packages[$node].version // empty] as $installed |
    .via[] | objects |
    ((.cwe // []) | index("CWE-506") != null) as $compromised |
    select($compromised or .severity == "high" or .severity == "critical") |
    (.range // "*") as $range |
    {
      id: ((.url // "") | sub(".*/"; "")),
      url: (.url // ""),
      title: (.title // ""),
      severity,
      compromised: $compromised,
      package: $package,
      versions: ([$installed[] | select(satisfies($range))] |
        if . == [] then $installed else . end)
    } |
    select(.id != "")] |
  group_by([.id, .package]) |
  map(.[0] + {
    severity: (max_by(.severity | severity_rank).severity),
    compromised: any(.[]; .compromised),
    versions: ([.[].versions[]] | unique)
  });

# The time in seconds since the epoch, of a time as npm view prints it,
# such as "2026-11-28T18:48:48.179Z".
def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;

# A time in seconds since the epoch as "2026-12-05 18:49 UTC", rounded up
# to the minute, so that it is never earlier than the time itself.
def utc_minute: (. / 60 | ceil) * 60 | strftime("%Y-%m-%d %H:%M UTC");

# Classifies a finding for each of its versions.
# Each output is the finding with one version, the first version that
# fixes it, when that was published, and when it passes the
# min-release-age.
#
# $ctx holds:
#   window  the min-release-age, in days
#   now     the time, in seconds since the epoch
#   base    the findings of the base branch, as {"<id> <package>": true},
#           or null where there is no base branch to compare with
#   skip    the advisories to skip, as {"<id>": <number of their issue>}
#   fixes   the first patched version of each advisory, from the GitHub
#           advisory database, as
#           {"<id>": [{package, first_patched_version}]}
#   times   the publish times of each package, as npm view prints them,
#           as {"<package>": {"<version>": "<time>"}}
#
# The first version that fixes a version is the lowest first patched
# version above it.
# An advisory can name a first patched version for each range it affects,
# such as 6.0.7 for "< 6.0.7" and 7.1.0 for ">= 7.0.0, < 7.1.0".
#
# The status is one of
#   compromised  a compromised release, which no issue can skip
#   skipped      an advisory whose issue was closed as not planned
#   new          an advisory that the base branch does not hold
#   unknown      the first fixed version or its publish time is unknown
#   unfixed      a version that no release fixes
#   takeable     a first fixed version that passed the min-release-age
#   waiting      a first fixed version younger than the min-release-age
# Each status but skipped and waiting fails the check.
def classify($ctx):
  . as $finding |
  ($ctx.fixes[.id] // null) as $fixes |
  (if .versions == [] then [null] else .versions end)[] as $version |
  ($finding | del(.versions)) + {version: $version} |
  .fixed = (if $version == null then null
    else [$fixes[]? | select(.package == $finding.package) |
      .first_patched_version // empty |
      select(version_key != null and version_key > ($version | version_key))] |
      min_by(version_key)
    end) |
  .published = (if .fixed == null then null
    else $ctx.times[$finding.package][.fixed] // null end) |
  .passes = (if .published == null then null
    else (.published | epoch) + $ctx.window * 86400 end) |
  .issue = $ctx.skip[.id] |
  .status = (
    if .compromised then "compromised"
    elif .issue != null then "skipped"
    elif $ctx.base != null and $ctx.base["\(.id) \(.package)"] == null then "new"
    elif $fixes == null or .version == null then "unknown"
    elif .fixed == null then "unfixed"
    elif .published == null then "unknown"
    elif .passes <= $ctx.now then "takeable"
    else "waiting"
    end);

# Whether a classified finding fails the check.
def fails: .status != "skipped" and .status != "waiting";

# The package of a classified finding and its version, as "debug 4.4.2".
def held: [.package, .version // empty] | join(" ");

# The command that takes the fix of a package before it passes the
# min-release-age.
# The exemption sits on the command line alone, since one in .npmrc would
# exempt every later release of the package.
def take_early: "npm update \(.) --min-release-age-exclude=\(.)";

# What the check of a pull request does about a classified finding, for a
# table.
# $repo is the repository of the issues.
def result($repo):
  (.passes // 0 | utc_minute) as $passes |
  if .status == "compromised" then "Stops the job before npm ci"
  elif .status == "skipped" then
    "Skipped, as [\($repo)#\(.issue)](https://github.com/\($repo)/issues/\(.issue)) was closed as not planned"
  elif .status == "new" then "Fails, as the pull request brings it in"
  elif .status == "unknown" then "Fails, as the first fixed version or its publish time is unknown"
  elif .status == "unfixed" then "Fails, as no release fixes it"
  elif .status == "takeable" then "Fails, as the fix passed the min-release-age on \($passes)"
  else "Warns until the fix passes the min-release-age on \($passes), then fails"
  end;

# Escapes the pipes in a cell of a Markdown table, which would split it.
def cell: gsub("\\|"; "\\|");

# The issue of an advisory, from its classified findings in every
# lockfile, each with the fields repo, branch and path: its id, whether
# it is of a compromised release, and the title and body of the issue.
# The body starts with a comment that names the advisory.
# The check of a pull request finds the issue by that comment.
# $repo is the repository of the issues.
def issue($repo):
  max_by(.severity | severity_rank) as $first |
  ([.[].package] | unique) as $packages |
  any(.[]; .compromised) as $compromised |
  {
    id: $first.id,
    compromised: $compromised,
    title: "Advisory \($first.id) in \($packages | map("`\(.)`") | join(", ")), rated \($first.severity)",
    body: ([
      "<!-- npm-audit: \($first.id) -->",
      "The advisory [\($first.id)](\($first.url)) is rated \($first.severity), and its title is “\($first.title)”. These lockfiles hold a version that it affects.",
      "",
      "| Repository | Branch | Lockfile | Package | Version | First fixed version | Check of a pull request |",
      "| --- | --- | --- | --- | --- | --- | --- |",
      (sort_by(.repo, .branch, .path, .package, (.version // "" | version_key))[] |
        "| \(.repo) | \(.branch) | \(.path) | \(.package) | \(.version // "") | \(.fixed // "None") | \(result($repo) | cell) |"),
      "",
      (if $compromised then
        "The advisory marks a compromised release. The check of a pull request stops the job before `npm ci` installs it, and no issue can skip it."
      else
        "To take the fix before it passes the `min-release-age` of the repository's `.npmrc`, run this in the directory of the lockfile, and commit the lockfile:",
        "",
        "```sh",
        ($packages[] | take_early),
        "```",
        "",
        "To have the check of a pull request and the daily audit skip the advisory, close this issue as not planned, with the reason in a comment. Reopening the issue undoes that."
      end),
      "",
      "The daily audit of blockr.ci updates this issue, and closes it once no lockfile holds a version that the advisory affects."
    ] | join("\n"))
  };
