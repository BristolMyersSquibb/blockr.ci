# blockr.ci

[![ci](https://github.com/BristolMyersSquibb/blockr.ci/actions/workflows/ci.yaml/badge.svg)](https://github.com/BristolMyersSquibb/blockr.ci/actions/workflows/ci.yaml)

Reusable GitHub Actions CI workflows for the [blockr](https://bristolmyerssquibb.github.io/blockr-site/) ecosystem.

## Usage

The examples track `@main`, as the blockr packages do. To pin a release
instead, see [Versions](#versions).

Consumer repo `.github/workflows/`:

### `ci.yaml` — PR + merge-queue gate

```yaml
on:
  pull_request:
  merge_group:

jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@main
    secrets:
      CODECOV_TOKEN: ${{ secrets.CODECOV_TOKEN }}
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

Leave the `pull_request:` trigger unfiltered. Adding `branches: main`
silently disables CI for stacked PRs (PRs whose base is another feature
branch) — they get no lint, no smoke, no signal at all until the base
is retargeted to `main`.

### `pkgdown.yaml` — site deploy on merge to main

```yaml
on:
  push:
    branches: main

name: pkgdown

jobs:
  pkgdown:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/pkgdown.yaml@main
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
    permissions:
      contents: write
```

PR-side pkgdown sanity checks live in `ci.yaml`'s `pkgdown-dev` job;
`pkgdown.yaml` only deploys. Consumers without a deployed site (e.g.
packages with Quarto-based docs) simply omit this workflow file.

That caller pushes the built site to the `gh-pages` branch, for a
repository whose Pages source is "Deploy from a branch". To publish from
Actions instead, with no branch involved, set `deploy: actions` and grant
the Pages scopes in place of `contents: write`:

```yaml
jobs:
  pkgdown:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/pkgdown.yaml@main
    with:
      deploy: actions
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
    permissions:
      contents: read
      pages: write
      id-token: write
```

The build then uploads `docs/` as a Pages artifact, and a second job
publishes it with `actions/deploy-pages` in the `github-pages`
environment. Switch the repository's Pages source to "GitHub Actions"
(Settings → Pages) before this caller reaches `main`, and delete
`gh-pages` once the first deploy is live.
Each Actions deploy replaces the whole site, where the branch deploy keeps files from earlier builds.
So the site that `js-state` deploys under `dev/` needs the branch deploy.

#### The site of `js-state` under `dev/`

Until the switch to the new stack, a package also deploys the site that its `js-state` branch builds, under `dev/`.
The package adds that branch to the trigger of its pkgdown workflow:

```yaml
on:
  push:
    branches: [main, js-state]
```

On `js-state`, the job sets pkgdown's development mode through the variable `PKGDOWN_DEV_MODE`, so that pkgdown writes the site into `docs/dev/`.
The branch deploy pushes `docs/` to `gh-pages` without removing what is there.
So a deploy from `js-state` leaves the root of the site alone, and a deploy from `main` leaves `dev/` alone.
With `deploy: actions`, each deploy replaces the whole site, so on `js-state` the job fails at once in that mode.

The runs of each branch take turns, as [Superseded runs](#superseded-runs) describes.
A run of `main` and a run of `js-state` can overlap, though.
When GitHub rejects a deploy because the other branch pushed `gh-pages` first, the deploy rebases its commit onto that push and pushes again.
The two branches change different files, so the rebase finds no conflict.

### `revdep.yaml` — reverse-dependency checks (optional)

Add a second `jobs:` entry alongside the `ci` entry, gated on
`merge_group`:

```yaml
jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@main
    secrets:
      CODECOV_TOKEN: ${{ secrets.CODECOV_TOKEN }}
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
  revdep:
    if: github.event_name == 'merge_group'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/revdep.yaml@main
    with:
      revdep-strict: |
        BristolMyersSquibb/blockr.dock
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

Pass secrets by name. `secrets: inherit` does not forward secrets
across organisations — the inherited values silently arrive blank in
the called job.

The workflow sets its own token scopes, so the caller needs no
`permissions:`: `contents: read`, `pull-requests: read` to fetch the
deps block from the PR body in the merge queue, and
`pull-requests: write` for the one job that comments on the pull
request. A caller that sets `permissions:`, or runs in a repository
whose default token is read-only, has to grant `contents: read` and
`pull-requests: write`, or GitHub fails the run before any job starts.
That holds without informational downstreams too, since GitHub checks
every job's request at startup, including a job that would be skipped.

Each leg installs the downstream's dependencies and the upstream in one
resolution, the upstream with its Suggests and built from the commit the
queue is testing, even where the downstream's `Remotes` pin it to a
branch. When the two packages' `Remotes` pin some other package to
different commits, that resolution fails, and the leg with it: no
library can hold both.

#### A branch of a downstream

An entry of `revdep-strict` or `revdep-info` can name a branch of its downstream after an `@`, as in `BristolMyersSquibb/blockr.dock@js-state`.
Its leg then checks out that branch instead of the default one, and fails if the downstream has no such branch.
This is for an upstream branch that works only against a matching branch of its downstream, such as an integration branch that several repositories share.

```yaml
  revdep:
    if: github.event_name == 'merge_group'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/revdep.yaml@main
    with:
      revdep-strict: |
        BristolMyersSquibb/blockr.dock@js-state
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

A deps block in the pull request body can still point the leg at another ref, as [Per-PR revdep refs](#per-pr-revdep-refs) describes.
Each repository is listed once.
A repository listed twice with different branches fails the `matrix` job, and so does an entry that is neither `owner/repo` nor `owner/repo@branch`.

#### Informational downstreams

A downstream in `revdep-strict` gates the merge: `revdep-all` fails
when its leg does, so each one added turns its flaky tests into the
upstream's merge-queue problem. List a downstream in `revdep-info`
instead to check it the same way, on the same queued commit, without
gating:

```yaml
  revdep:
    if: github.event_name == 'merge_group'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/revdep.yaml@main
    with:
      revdep-strict: |
        BristolMyersSquibb/blockr.dock
      revdep-info: |
        BristolMyersSquibb/blockr.code
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

Those legs run in the `revdep-info` job, which `revdep-all` does not
wait for, so neither a failure there nor a slow leg holds the queue.
The job starts only once `revdep-all` has reported, and runs at most
four legs at a time. An account runs a limited number of jobs at once
across all its repositories, 20 on GitHub's free plan, so informational
legs started beside the strict ones could leave those waiting for a
runner.

Once the last informational leg finishes, the `report` job writes their
outcome into one comment on the pull request, rewritten on each queue
run, and into its own job summary. The comment can land after the
merge, which is enough for a tier that informs rather than gates. Each
row links its leg's log, and a leg that did not pass also gets the
downstream's own workflow runs at the head of the branch its entry
names, or of its default branch for an entry that names none, so a
failure the downstream already has there reads as such.

A downstream goes in one list or the other. One listed in both fails
the `matrix` job, and `revdep-all` with it.

The `revdep-strict` input used to be called `revdep-packages`. The old
name still feeds the strict list, with a warning in the run, until a
later release removes it.

### `release.yaml` — CRAN pre-submission checks (optional)

CRAN runs check flavours the `ci.yaml` matrix does not: AddressSanitizer,
UndefinedBehaviorSanitizer, valgrind, a no-long-double build, a
Suggests-free build and `rchk`. For a package with compiled code those
are where a submission gets rejected, and without this workflow the
first signal is CRAN's own check page, after the upload.

The flavours come from R-hub in two shapes. Most are public
[containers](https://r-hub.github.io/containers/) pulled straight from
ghcr.io; the rest — `m1-san`, `windows`, `macos`, `macos-arm64` — are
virtual machines and run on a GitHub runner directly. Both shapes are
resolved by `r-hub/actions/setup`, so neither needs an R-hub account nor
the `rhub` package. Give this one a workflow file of its own rather than
a second `jobs:` entry in `ci.yaml` — see
[Why a separate file](#why-a-separate-file):

```yaml
on:
  pull_request:
    types: [opened, reopened, synchronize, labeled]
  merge_group:

name: release

jobs:
  release:
    if: >-
      github.event.action != 'labeled' ||
      github.event.label.name == 'release'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/release.yaml@main
    with:
      release-platforms: |
        nosuggests
      recheck-which: strong
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

One flavour, because that is what a pure-R package can use. Every
blockr package is pure R today — none carries `src/` or `LinkingTo` —
while the sanitizer, valgrind and `rchk` images all exist to check
compiled code. Listing `rchk` on a package with no shared object does
not idle, it reddens: `r-hub/actions/run-check` resolves
`/opt/R/devel-rchk/packages/lib/<pkg>/libs/<pkg>.so.bcheck` and fails
the leg when that file is absent, and a pure-R install never creates it.

For a package that does carry compiled code — `typedjson`, the package
this was built for — the list is the long one:

```yaml
      release-platforms: |
        clang-asan
        gcc-asan
        clang-ubsan
        m1-san
        valgrind
        rchk
        nosuggests
```

The caller's `if:` skips the run that any label other than `release`
would start, and nothing else. The `labeled` type fires for every
label, and the inner jobs test
that `release` is present rather than which label was just added, so
without the `if:` every label on a release pull request would re-run
the whole flavour matrix on a commit it has already checked. Keep the
gate that narrow. A skipped caller removes the nested contexts
altogether rather than reporting them as skipped, which makes
`release / release-all` impossible to require — the same trap the
`revdep` caller sits in, measured in
[#52](https://github.com/BristolMyersSquibb/blockr.ci/issues/52).
A label event is safe to skip only because it lands on a commit that
already has an `opened`, `synchronize` or `reopened` run, and that run
reports `release-all`.

#### Choosing the platform list

The list is per-repo rather than derived, because the relevant flavours
are partly a maintainer judgement no heuristic recovers. It is also
stable in a way the `revdep.yaml` lists are not: a dependency graph moves under
you, while a platform list only changes when a package gains or loses
compiled code.

| Property of the package | Flavours worth listing |
|---|---|
| `src/` or `LinkingTo` | `clang-asan`, `gcc-asan`, `clang-ubsan`, `valgrind` |
| Alignment or endianness assumptions in that C | `m1-san` |
| Direct R C API use | `rchk` |
| Non-empty `Suggests` | `nosuggests` |
| Numeric sensitivity, BLAS, endianness | `nold`, `atlas`, `mkl` — judgement, not derivable |

The `nosuggests` row applies to pure-R packages too: unguarded use of a
suggested package is a routine CRAN rejection, so a package listing only
`nosuggests` still gets a useful leg. The `rchk` row is worth separating
from "has compiled code" — a package can carry compiled code that never
touches the R API, and `rchk` only means something when it does.

The `m1-san` row is the one that is not a container. It is ASAN plus
UBSAN on macOS ARM, and it earns a separate row from the Linux
sanitizers because it is a different architecture rather than a second
opinion on the same one — a finding that only reproduces on Apple
silicon is invisible to `clang-asan`. Being a virtual machine, it is
also the slowest and priciest leg in the list, so it belongs on a
package that vendors C rather than on every list by default.

Names are matched against R-hub's own platform list, which means CRAN
names and aliases resolve too: `asan` reaches `clang-asan`, and
`r-oldrel-windows` reaches Windows on oldrel. An unrecognised name fails
the `matrix` job by name in seconds. The resolved name is what the check
context is called, R version included where the platform carries one —
`m1-san` reports as `release / m1-san (R-devel)`.

The input defaults to empty, which skips the matrix and reports success.
A consumer can wire the caller in, add the required check, and choose a
list later.

Foreign-architecture flavours (`s390x`, for big-endian checks) are out
of scope here. Running one needs `binfmt` registered before the job
container starts, and a reusable workflow has no step that runs earlier
than its own container setup.

Quarto is the other gap. Each container manages its own toolchain, and
`r-hub/actions/setup-deps` installs no Quarto, so a consumer whose
vignettes are `.qmd` rather than `.Rmd` will fail the vignette build on
every flavour that does not already pass `--no-build-vignettes`. That
rules the workflow out for `blockr.core` and `blockr.dag` as they stand;
`typedjson`, the package this was built for, is `.Rmd` throughout. This
is also why `release.yaml` carries no `QUARTO_VERSION` and stays out of
the [Quarto pin](#quarto-pin) bump list.

#### Running the checks

Apply the `release` label to the release-prep pull request. The pull
request is the commit being submitted, so it is the thing worth
checking; a release tracking *issue* has no commit to report a status
against and could not back a required check at all.

The label marks the pull request as a release candidate — a mode rather
than a one-shot "run now" button. It stays on for the life of the
branch, and the flavours re-run on every push while it is there.

Running on each push is the point rather than a cost. The tarball is
built from a commit on this pull request, before it merges, so every
push produces a new release candidate; checking only the commit that
happened to be current when the label went on would leave the submitted
one unchecked. It also keeps `release / release-all` an honest gate —
green for the head commit because the flavours passed on it, not because
nothing ran.

A push cancels the legs still running for the commit it replaces, which
is no longer the candidate — see [Superseded runs](#superseded-runs).

The check still reports success on an unlabelled pull request, so
forgetting the label skips the checks silently rather than blocking the
merge. That is the one soft edge in the design, and it is deliberate:
the alternative is charging every ordinary pull request for a valgrind
run.

On `merge_group` the workflow passes through without doing the work,
mirroring `revdep.yaml`, which does the reverse. A label-gated condition
produces nothing on a `merge_group` ref — there is no pull request and
no label there — so the real work could not run at the queue even in
principle, and a required context that is never created burns the
queue's `check_response_timeout_minutes` instead of merging.

#### Why a separate file

Adding `labeled` to `ci.yaml`'s `on:` block would re-run all of `ci` on
every label change on every pull request, and a `jobs:` entry there
would report as `ci / …` instead of keeping the context at
`release / release-all`.

#### Reverse dependencies at release time

This workflow covers the platform flavours only. Reverse dependencies
at release time are a different question from the one `revdep.yaml`
answers — see [Reverse dependencies before a CRAN submission](#reverse-dependencies-before-a-cran-submission).

### `release-gate.yaml` — mechanical release checks (optional)

The `release.yaml` flavour matrix covers the expensive half of a release
check. The cheap half — does the version have three components, is the
`Remotes` field gone, does every documented function say what it
returns — was a manual checklist, and being manual is what made it
unreliable: a maintainer runs the check, sees it clean, ticks the box,
then edits a vignette three commits later. The tick records that
something was true once, not that it is true at the commit about to be
submitted.

These checks take seconds each, so they run on every push to the release
pull request and report against its head commit. Same trigger as
`release.yaml` — the `release` label — and a workflow file of its own
for the same reason:

```yaml
on:
  pull_request:
    types: [opened, reopened, synchronize, labeled]
  merge_group:

name: release-gate

permissions:
  contents: read
  pull-requests: write

jobs:
  release-gate:
    if: >-
      github.event.action != 'labeled' ||
      github.event.label.name == 'release'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/release-gate.yaml@main
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

Required-status-checks row: `release-gate / release-gate-all`. The
caller's `if:` is the one `release.yaml` uses, and no wider, for the
reason given under
[`release.yaml`](#releaseyaml--cran-pre-submission-checks-optional).

The one input, `image`, is optional and off by default, so a caller sets nothing.
Everything checked is derived from the repository, and `BLOCKR_PAT` falls back to `GITHUB_TOKEN`.
So the workflow is callable from a repository outside the fleet that holds no secrets at all — `nbenn/typedjson` does not use `ci.yaml` and is the package most in need of this gate.

The `pull-requests: write` grant is what lets the report job write its
comment. Without it the job warns and carries on, since the same detail
is already in each job's step summary; on a pull request from a fork the
token is read-only whatever the caller declares, and the same fallback
applies.

#### Hard gates

| Check | Catches | Job |
|---|---|---|
| Version has exactly three components | Submitting a development version | `gate` |
| No dependency pinned to a `.9000` version | An unreleasable dependency | `gate` |
| No `Remotes` field | A dependency CRAN cannot resolve | `gate` |
| `NEWS.md` not build-ignored, no stale `inst/NEWS.Rd` | Repo-shape mistakes | `gate` |
| No placeholder vignette titles | Template text reaching CRAN | `gate` |
| A `\value` section on every documented function | An `Rd` CRAN sends back | `docs` |
| Regenerating the README leaves the tree clean | A README that no longer matches its source | `docs` |

The two jobs split by **cost**, not by topic. The `gate` job reads
`DESCRIPTION`, `.Rbuildignore` and the vignette headers, and its only
dependency is `desc` — two recursive packages, and the one that owns the
`DESCRIPTION` grammar, so the dependency parsing is not hand-rolled. The
`docs` job needs `devtools` (94 recursive dependencies) and the package
itself installed. Splitting them keeps a wrong version number visible in
seconds, long before the dependency tree has resolved.

Each check in `gate` reports independently rather than stopping at the
first failure, because fixing one thing per push is how a release branch
grows five pushes.

#### What devtools carries, and what it cannot

Where devtools exports a function that returns a usable value, this
workflow calls it rather than reimplementing it:

| Checklist item | How it runs here |
|---|---|
| `urlchecker::url_check()` | Called directly, in `soft` |
| `devtools::build_readme()` | Called directly, in `docs` |
| `devtools::check_doc_fields()` | Called directly, in `docs` |
| `devtools::spell_check()` | Its body — `spelling::spell_check_package()` — called directly, in `soft` |
| `devtools::release_checks()` | Reimplemented, in `gate` — see below |
| `devtools::check(remote = TRUE, run_dont_test = TRUE)` | `rcmdcheck` with `--as-cran --run-donttest` and `_R_CHECK_CRAN_INCOMING_REMOTE_`, in `soft` |

Calling `spell_check()` rather than the function it wraps would pull
devtools' 94 recursive hard dependencies into a job that needs
`spelling`'s 12, for the same check.

Two checklist items are deliberately absent. Results from
`devtools::check_win_devel()` arrive by email 15–30 minutes later, so
nothing in CI can gate on them, and `check(manual = TRUE)` wants a LaTeX
toolchain the job would pay for on every push. Both stay on the
maintainer's release checklist.

##### Why `release_checks()` is the exception

Its five checks are not exported, and they route through
`devtools:::check_status()`, which returns `NULL` whether the check
passed or failed — measured, on both branches. A script calling a
*failing* `check_version()` exits 0, so a job built on it would be green
regardless of what it found.

The finding does exist, but only as cli-formatted text on **stderr**:

```
stdout:  "Checking version number has three components..."
stderr:  "✖ WARNING: version (0.1.1.9001) should have exactly three components"
return:  NULL
```

So the alternative to reimplementing is grepping a message stream
through `:::`, which couples to devtools' print formatting rather than
to its logic. Reimplementing the rule is the smaller coupling, and it
reproduces devtools' verdicts: measured, it fails `blockr.ggplot` on
three counts, `blockr.core` on its `Remotes` field, and passes
`typedjson`.

One divergence is deliberate. The vignette-title check reads the headers
itself instead of calling `tools::pkgVignettes()`, which resolves
vignettes through the registered engines — so on a runner without the
quarto package every `.qmd` is invisible to it and the check passes by
finding nothing, a false green on exactly the packages in this fleet.

Only `\value` is gated, though `check_doc_fields()` defaults to
`c("value", "examples")`. The second does not hold across this fleet:
measured, `blockr.core` is missing `\examples` in 35 `Rd` files,
`blockr.dplyr` in 10, `blockr.ui` in 6 and `blockr.ggplot` in 3, against
one single missing `\value` between them. A gate every package fails on
its first run is a gate that gets switched off, and CRAN treats the two
differently anyway.

#### Soft checks

Some results are worth seeing on every push without blocking a
submission. Spelling, `urlchecker::url_check()` and the NOTEs from an
`--as-cran` run turn on jargon, third-party redirects, transient 503s
and CRAN's own incoming-feasibility service, and a volatile signal used
as a gate is one that gets ignored or switched off — the same argument
`r-devel/recheck` makes about itself.

Those run in the `soft` job, which is deliberately absent from
`release-gate-all` and so never required. A finding there never reddens
the job; a red `soft` row means the checks could not be computed, which
is worth seeing and blocks nothing.

The `--as-cran` leg is not a second copy of what `ci.yaml` already does.
That matrix checks `--as-cran` and fails on any NOTE, but with
`_R_CHECK_CRAN_INCOMING_` off it never reaches the checks a submission
is actually read against: new-submission notes, the licence and URL
scan, the `DESCRIPTION` spell check, the maintainer address. This job
turns them on, and adds `--run-donttest` so the `\donttest{}` examples
CRAN runs on submission run here too.

#### Where the output goes

Reporting into the job log alone defeats the purpose, since nobody opens
a green job. Two mechanisms, combined on purpose:

- **Step summaries.** Each job writes its detail to
  `$GITHUB_STEP_SUMMARY`, which needs no permissions at all and so is
  the path that always works.
- **One sticky comment.** The `report` job rewrites a single
  pull-request comment rather than appending, so it always describes the
  head commit instead of leaving a thread of stale ones. It runs on
  failure too — a red gate is exactly when the detail is worth having.

The comment is written with `gh api` against an HTML-comment marker
rather than through a third-party sticky-comment action: every
repository in the fleet calls this workflow, so a marker grep and one
`PATCH` is a better trade than another supply-chain edge.

The `recheck` result is linked from the comment rather than embedded in
it. That check lives in `release.yaml`, on a different clock — it builds
containers for tens of minutes while this gate finishes in seconds — so
any conclusion readable at comment time would be "queued", and a comment
rewritten per push would never catch up. A link to the commit's own
check list cannot go stale.

### `connect-deploy.yaml` — pull-mode Posit Connect deploys

Publishes git-backed ("pull-mode") deployments to Posit Connect, for a
Connect that sits on an internal network a GitHub runner cannot reach.
Deployment is inverted: Connect polls a branch and redeploys when it
advances. The workflow regenerates the per-deploy `manifest.json` and
commits it — from inside the merge queue — to a derived `connect-<base>`
branch (`connect-main`, `connect-test`) that Connect watches. Source
branches stay clean, with no manifest and no per-PR manifest churn.

Caller workflow in the deployment repo (default `auth: app` — push
`connect-*` with a GitHub App, paired with a locked `connect-*` ruleset):

```yaml
name: connect-deploy
on:
  pull_request:
  merge_group:

jobs:
  connect-deploy:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/connect-deploy.yaml@main
    permissions:
      contents: read
    with:
      r-version: "4.4.2"
    secrets:
      APP_ID: ${{ secrets.CONNECT_DEPLOY_APP_ID }}
      APP_PRIVATE_KEY: ${{ secrets.CONNECT_DEPLOY_APP_PRIVATE_KEY }}
```

For a repo whose org permits deploy keys but not Apps, use
`auth: deploy-key` — push `connect-*` over SSH with a repo deploy key on
the `connect-*` bypass. Same locked-branch guarantee as the App, with the
least setup:

```yaml
jobs:
  connect-deploy:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/connect-deploy.yaml@main
    permissions:
      contents: read
    with:
      auth: deploy-key
      r-version: "4.4.2"
    secrets:
      DEPLOY_KEY: ${{ secrets.CONNECT_DEPLOY_SSH_KEY }}
```

For a repo that can provision neither an App nor a deploy key (e.g. a
locked-down EMU org where both are gated), use `auth: token` — push
`connect-*` with the workflow's own `GITHUB_TOKEN`, no App, no
environment, no secrets, paired with an **unprotected** `connect-*`:

```yaml
jobs:
  connect-deploy:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/connect-deploy.yaml@main
    permissions:
      contents: write
    with:
      auth: token
      r-version: "4.4.2"
```

The job is a no-op on `pull_request` (so the required check stays green
and the PR is queueable) and the real publisher on `merge_group`. In app
mode, pass secrets by name. The `permissions:` differ by mode — see
[Auth modes](#auth-modes) for why, and for the security pairing each
mode requires.

The full consumer-side configuration — GitHub App, branch ruleset,
protected environment, required checks — is operational repo settings,
mostly one-time, and several pieces are load-bearing for security. See
[Connect deployment setup](#connect-deployment-setup).

## Composite actions

The reusable workflows above are the packaged way to consume this repo,
but each release check is also a **composite action** that a workflow of
your own can call directly, the way `r-lib/actions` is built. Reach for
one of these when you want a single check without `release-gate.yaml`'s
job structure, label gating or reporting.

| Action | Checks | Fails on a finding | Needs |
|---|---|---|---|
| `release-gate` | Version shape, dev-version pins, `Remotes`, `NEWS.md` shape, vignette titles | yes | R; installs `desc` itself |
| `release-docs` | A `\value` on every documented function, and a README current with its source | yes | `devtools` and the package's dependencies |
| `release-soft` | Spelling, URLs, `--as-cran` NOTEs | **no**, always exits 0 | `spelling`, `urlchecker`, `rcmdcheck` and the package's dependencies |
| `sticky-comment` | — writes one pull-request comment, rewritten in place | no | `pull-requests: write` |

The three check actions share one convention rather than any shared
code: each appends its result as markdown to the `summary-file` you pass
and to `$GITHUB_STEP_SUMMARY`. Point several at the same directory and a
later job can `cat` them in filename order, which is all
`release-gate.yaml`'s `report` job does.

```yaml
- uses: BristolMyersSquibb/blockr.ci/.github/actions/release-gate@main
  with:
    summary-file: ${{ runner.temp }}/parts/10-gate.md

- uses: BristolMyersSquibb/blockr.ci/.github/actions/sticky-comment@main
  with:
    marker: '<!-- my-workflow -->'
    body-file: comment.md
```

Give `sticky-comment` a marker unique to your workflow. It finds its
comment by matching the marker against the start of each existing one,
so two workflows sharing a marker will overwrite each other. In the
merge queue, whose event names no pull request, it comments on the one
the queue ref names.

The dependency-resolution and deploy helpers in the same tree —
`parse-deps`, `check-suggests`, `setup-r-rhel`, `install-deps` — are composite actions
too, and callable the same way. So is `revdep-report`, which composes
`revdep.yaml`'s comment on its informational downstreams from the
outcome each leg records.
So is `npm-audit`, which audits the lockfile of a package before `npm ci` installs it, as [TypeScript gates](#typescript-gates) describes.

Each action's script is exercised by `bats` under
`.github/actions/tests/`, which `bats.yaml` runs on any change below
`.github/actions/`.
So is the script that works out what the image holds, `.github/image/packages.sh`, and `bats.yaml` runs on a change below `.github/image/` too.

## Versions

Releases are tagged `v1.2.3` and published as immutable GitHub
releases. A caller that would rather hold a known-good version than
track `@main` pins the tag, or the commit it names with the tag in a
trailing comment:

```yaml
jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@v0.1.0
```

```yaml
uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@<sha> # v0.1.0
```

With a `.github/dependabot.yml` like the one below, Dependabot then
proposes each upgrade as a pull request, in either form, and rewrites
the comment along with the SHA:

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: weekly
```

A release is a tag on a commit of `main`, and everything this
repository contributes to a pinned caller's run comes from that commit.
The workflows reach this repository's own actions through `$/`
references, such as `uses: $/.github/actions/parse-deps`, which GitHub
resolves to the repository of the file holding them, at the commit that
is running. A caller on `ci.yaml@v0.1.0` therefore runs `parse-deps` as
tagged, and one on `@main` runs it as `main` holds it.

Immutability keeps a tag on the commit it was published with: the tag
can't be moved, and even deleting the release does not free its name
for another commit.

To cut a release, run the `tag` workflow on `main` with the version,
from the Actions tab or as `gh workflow run tag.yaml -f version=1.2.3`.
It refuses a workflow that names this repository with a ref of its own
rather than through `$/`, tags the commit it runs on, publishes the
release with generated notes, and fails if the release came out
mutable, which it does when "Enable release immutability" is off under
Settings → General → Releases. Bump the major version for a release
that asks something of callers: a removed input, a renamed required
check, a scope they now have to grant. Below 1.0.0, such a release
bumps the minor version instead.

## Pipeline

| Trigger | Jobs |
|---|---|
| `pull_request` | `lint`, `smoke`, `pkgdown-dev`, `coverage`, `docs`, `typescript` (if configured) — in parallel |
| `merge_group` | `check` matrix → `check-all`; `revdep` matrix → `revdep-all` (if configured), then `revdep-info` matrix → `report`, gating nothing (if configured) |
| `push: main` | `pkgdown.yaml` deploy (if configured) |
| `push: js-state` | `pkgdown.yaml` deploy under `dev/` (if configured) |

PR jobs run in parallel for fast feedback. The expensive multi-platform
`check` matrix and reverse-dependency checks are reserved for the merge
queue — they gate the merge but never block PR iteration.

The `check-all`, `revdep-all`, `release-all` and `release-gate-all` jobs
aggregate their respective matrices into a single stable name, so
adding/removing a platform, a revdep package or a gate doesn't churn the
required-checks list.

### Release mode

A pull request labelled `release` adds to that split. The tarball is
built from a commit on the pull request and submitted **before** the
branch merges, so anything the merge queue would tell you arrives too
late to act on. Everything that gates a submission therefore also runs
on the pull-request ref, on every push:

| Job | Ordinary PR | Release PR | Merge queue |
|---|---|---|---|
| `lint`, `smoke`, `pkgdown-dev`, `coverage`, `docs`, `typescript` | runs | runs | skipped |
| `ci / check` (macOS, Windows, oldrel) | skipped | **runs** | runs |
| `ci / check` (devel) | skipped | **runs** | runs with `image`, skipped without |
| `release` (R-hub flavours) | skipped | **runs** | skipped |
| `release-gate` (mechanical checks) | skipped | **runs** | skipped |
| `release-gate / soft` (URLs, `--as-cran` notes) | skipped | **runs**, reports without gating | skipped |
| `recheck` (CRAN-style revdeps) | skipped | **runs**, if the package has CRAN dependents | skipped |
| `revdep` (downstream GitHub branches) | skipped | skipped | runs |

The label is read straight from the event payload —
`contains(github.event.pull_request.labels.*.name, 'release')` — so the
whole mechanism is one condition per job, with no detection step
anywhere.

The queue keeps running the full pipeline for a release pull request,
same as any other. Skipping the `check` matrix there would save a run,
but the queue tests the would-be merge commit rather than the pull
request head, and dropping it would reopen exactly the red-`main` gap
described below. Our `revdep` likewise keeps running at the queue: it
gates the merge, while `recheck` answers the different question the
submission asks — see [Reverse dependencies before a CRAN
submission](#reverse-dependencies-before-a-cran-submission). A release
pull request is rare enough that paying for the queue leg twice over is
the cheaper mistake.

The R-devel leg of `ci / check` is the one exception.
Without `image`, it runs on a release pull request only, never at the queue.
The leg builds its dependencies from source, so in blockr.core's queue it took 15–22 minutes, against 3–7 for the other legs, and every queue entry waited for it.
In 187 queue runs, it found nothing that the other legs missed ([#95](https://github.com/BristolMyersSquibb/blockr.ci/issues/95)).
An R-devel failure can therefore reach `main`.
It then shows up at the next release.

With `image`, the leg runs in an image that holds its dependencies, built from source once a day.
The leg then builds only what the image lacks.
So it runs at the queue again, and an R-devel failure shows up at the merge that causes it.
See [Prebuilt image](#prebuilt-image).

### Merge queue

Without GitHub's merge queue enabled, `merge_group` events never fire
and the multi-platform `check` matrix never runs — a green PR can then
produce a red `main` when one of the matrix platforms fails. Enabling
the merge queue closes that gap: the queue runs the full pipeline
against the would-be merge commit and blocks the merge on failure.

To enable, in the consumer repo's branch protection settings for `main`:

1. **Require a pull request before merging**.
2. **Require status checks to pass** — list these stable names:
   - `ci / lint`
   - `ci / smoke`
   - `ci / pkgdown-dev`
   - `ci / coverage`
   - `ci / docs`
   - `ci / typescript` (if `typescript-dir` is set)
   - `ci / check-all`
   - `revdep / revdep-all` (if `revdep.yaml` is configured)
   - `release / release-all` (if `release.yaml` is configured)

   Skipped jobs satisfy required checks, so the queue accepts the
   PR-only jobs as `skipped` on `merge_group` refs (and vice versa for
   `check-all` / `revdep-all` on PR refs).

   Adding a context to this list is per-repo GitHub-side config that no
   workflow can do for itself. Add `release / release-all` only once the
   caller is wired in and reporting — a required context that is never
   created sits at "Expected — waiting for status" rather than being
   treated as skipped, which is
   [#52](https://github.com/BristolMyersSquibb/blockr.ci/issues/52).
   The `merge_group` half of `release.yaml`'s pass-through follows from
   that finding plus `check_response_timeout_minutes` rather than from a
   run anyone has watched, so confirm it on the first repo that adopts
   this before adding the context to another ruleset.
3. **Require merge queue** — leave the merge method as **merge commit**
   (squash and rebase strip the merge metadata downstream branches use
   to stay aligned).

Stacked PRs (PRs whose base is not `main`) still merge as plain pushes
to the parent feature branch and bypass the queue — that is intentional;
the queue is reserved for `main`.

### Superseded runs

The `ci.yaml`, `release.yaml` and `release-gate.yaml` workflows each run
one at a time per pull request. A push cancels the run still checking
the commit it replaces, which on a release pull request includes flavour
legs allowed three hours each. Any other pull-request event — reopening,
or applying the `release` label — re-checks the commit already being
checked, so it waits for the run in progress instead of discarding it.

Runs outside a pull request never share a group. Each merge-queue entry
and each push is keyed on its own run id, so no queue entry waits on
another, and a caller that also runs `ci.yaml` on pushes to `main` still
checks every push.

Taking turns also orders the writes to the `release-gate` comment, so a
run for an older commit cannot rewrite it after the run for a newer one.

Each group lives in the calling repository, under a prefix per
workflow: `blockr-ci-`, `blockr-release-` and `blockr-release-gate-`.
The prefixes are spelled out rather than taken from
`${{ github.workflow }}`: in a called workflow that resolves to the
caller's name, and a group that caller and called workflow share
cancels the caller.

The `pkgdown.yaml` build never cancels.
The runs of one branch publish the same part of the site, so they run one at a time per branch: a push that arrives mid-build waits for it and replaces any older push of that branch still waiting, and the newest build is the last to land.
The runs of `main` publish the root of the site and those of `js-state` publish `dev/`, so each branch has a group of its own.
A group holds one waiting run.
With one group for both branches, a push to `js-state` would cancel the waiting run of a push to `main`, and the root of the site would miss that push.
The job that pushes the site to `gh-pages` takes turns per branch as well, in a group of its own, so the deploys keep the order of the builds.

### Reverse dependencies before a CRAN submission

The `revdep.yaml` workflow answers the development-state question: it
installs each downstream package from its GitHub branch, so it catches a
change that breaks the siblings as they stand today. That is the right
check for ordinary development and should keep running as it does. A
release has to ask something else — whether the change breaks what CRAN
currently ships — and the two diverge precisely when it matters, since a
sibling's `main` may already carry an adaptation the published version
lacks.

The CRAN-shaped answer already exists as
[`r-devel/recheck`](https://github.com/r-devel/recheck), a reusable
workflow running a CRAN-style reverse dependency check in the
`rcheckserver` container. Set `recheck-which` to `strong` or `most` and
`release.yaml` calls it on every push to a labelled release pull
request, alongside the flavour matrix.

Two settings, split along whether there is a judgement to make. The
`recheck-which` input sets the depth, which is a genuine choice. Whether
the package has any CRAN dependents at all is not — it is a fact, and unlike
the platform list it moves without anyone touching the repo, since a
package with no dependents today gains its first next month. So the
workflow derives that half: it asks CRAN for the package's reverse
dependencies and skips `recheck` when there are none.

That makes the setting safe to turn on before it does anything. A first
release, where nothing on CRAN depends on the package yet, skips in
seconds rather than building a container to check nothing — and starts
checking dependents by itself once they exist, with no second edit to
remember. The `strong` and `most` values are R's own
`tools::package_dependencies()` shorthands, passed through untranslated,
so the depth here and the depth upstream cannot drift apart.

It runs automatically but does **not** gate. The job sits outside
`release-all`, so it never appears in `required_status_checks` — upstream
rules it out as a gate, since a reverse dependency check "is typically
too volatile to use as an automatic pass/fail CI test", turning on
platform, hardware, network and unrelated failures in other people's
packages. Running it per push keeps the summary and the per-package
artifacts fresh for whichever commit gets submitted; reading them is a
person's job.

Two caveats worth carrying wherever its results are quoted. It runs
`r-release` on Ubuntu rather than CRAN's `r-devel` on `debian:testing`,
because binary packages have to exist for the check to be practical at
all, so results can differ from CRAN's. And a package with no CRAN
dependents has nothing to check, which is the normal case for a first
release.

## Inputs

### `ci.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `lintr-exclusions` | newline-separated list | `''` | File paths to exclude from linting |
| `coverage-threshold` | number | `0` | Minimum coverage percent for the `coverage` job to pass. `0` disables the gate; coverage is still uploaded to Codecov. |
| `r-version` | string | `''` | R version for the PR-leg jobs (lint, smoke, pkgdown-dev, coverage, docs, typescript). Default (`''`) runs them on `release`. Set it (e.g. `4.4.2`) for a deploy app pinned to one runtime, so its PR checks — notably the `smoke` R CMD check — exercise the deployment target. The merge-queue `check` matrix is unaffected. Pair with `connect-deploy.yaml`'s `r-version` to gate against the version Connect serves. |
| `error-on` | string | `''` | R CMD check severity that fails the `smoke` and `check` jobs (passed to `check-r-package`'s `error-on`). Default (`''`) fails on any NOTE (`'"note"'`), holding the 0-errors/0-warnings/0-notes bar. A deploy app that declares unused `Imports` on purpose (so the Connect manifest ships them) sets `'"warning"'` to tolerate the resulting NOTE. |
| `typescript-dir` | string | `''` | Directory of the package's `package.json`, relative to the repository root, such as `.`. Setting it turns on the `typescript` job; the default (`''`) skips it. The tests must write their coverage to `coverage/lcov.info` in that directory, which the job uploads to Codecov. See [TypeScript gates](#typescript-gates). |
| `image` | boolean | `false` | Run the Ubuntu jobs in the image that `image.yaml` builds every day, rather than installing R, their tools and their system packages while they run. With it, the R-devel leg of the `check` matrix runs at the merge queue as well. See [Prebuilt image](#prebuilt-image). |
| `skip-pkgdown` | boolean | `false` | DEPRECATED — pkgdown moved to `pkgdown.yaml`. No-op. |
| `revdep-packages` | newline-separated list | `''` | DEPRECATED — moved to `revdep.yaml`, where it is now `revdep-strict`. No-op. |

### `revdep.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `revdep-strict` | newline-separated list | `''` | Downstream packages to reverse-dep check, each as `owner/repo`, or as `owner/repo@branch` to check that branch. See [A branch of a downstream](#a-branch-of-a-downstream). A failing leg fails `revdep-all`, so these gate the merge. |
| `revdep-info` | newline-separated list | `''` | Downstream packages checked the same way, in the same form, without gating the merge, once `revdep-all` has reported and four at a time at most. Their outcome goes to the pull request as one comment. See [Informational downstreams](#informational-downstreams). |
| `image` | boolean | `false` | Run the legs of both tiers in the image that `image.yaml` builds every day, the one tagged `release`, rather than installing R, their tools and their system packages while they run. See [Prebuilt image](#prebuilt-image). |
| `revdep-packages` | newline-separated list | `''` | DEPRECATED — renamed `revdep-strict`. Still added to it, with a warning, until a later release removes it. |

### `release.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `release-platforms` | newline-separated list | `''` | R-hub platforms to check in, named as R-hub names them — `clang-asan`, `valgrind`, `rchk`, `nosuggests`, `m1-san`, … Commas work too. Container and virtual-machine platforms both resolve; an unknown name fails the matrix. Empty skips the matrix and reports success. See [Choosing the platform list](#choosing-the-platform-list). |
| `recheck-which` | string | `''` | Depth of the CRAN-style reverse dependency check run via `r-devel/recheck`: `strong` (Depends, Imports, LinkingTo) or `most` (those plus Suggests). Empty disables it. When set, the check still runs only if the package actually has CRAN dependents. Never gates — see [Reverse dependencies before a CRAN submission](#reverse-dependencies-before-a-cran-submission). |
| `image` | boolean | `false` | Run the `revdeps` job, which counts the reverse dependencies on CRAN, in the image that `image.yaml` builds every day, the one tagged `release`. The flavour checks and `recheck` are unaffected. See [Prebuilt image](#prebuilt-image). |

### `pkgdown.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `deploy` | string | `branch` | How the built site reaches GitHub Pages. With `branch`, a second job pushes `docs/` to the `gh-pages` branch, and the caller grants `contents: write`. With `actions`, a second job publishes `docs/` with `actions/deploy-pages`; the caller grants `contents: read`, `pages: write` and `id-token: write`, and the Pages source must be "GitHub Actions". See [`pkgdown.yaml`](#pkgdownyaml--site-deploy-on-merge-to-main). On `js-state`, the job needs `branch`, as [The site of `js-state` under `dev/`](#the-site-of-js-state-under-dev) explains. |
| `image` | boolean | `false` | Run the `pkgdown` job in the image that `image.yaml` builds every day, the one tagged `release`, rather than installing R, its tools and its system packages while it runs. The deploy jobs are unaffected. See [Prebuilt image](#prebuilt-image). |

### `release-gate.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `image` | boolean | `false` | Run the `gate`, `docs` and `soft` jobs in the image that `image.yaml` builds every day, the one tagged `release`, rather than installing R, their tools and their system packages while they run. See [Prebuilt image](#prebuilt-image). |

The checks are derived from the repository, so a caller needs to set nothing.
That keeps the workflow callable from outside the fleet.

### `connect-deploy.yaml`

| Input | Type | Default | Purpose |
|---|---|---|---|
| `r-version` | string | `4.4.2` | R version installed from Posit's centos-8 build; becomes `platform` in the manifest, so it must be an R version Connect offers. |
| `repos` | string | `…/centos8/latest` | centos8 PPM binary repo the deps install from, recorded verbatim in the manifest as the repo Connect restores from. Default is the rolling centos8 snapshot; pass a dated snapshot (`…/__linux__/centos8/2026-06-01`) to freeze versions, or an internal mirror serving RHEL 8 binaries. See [Binary installs on Connect](#binary-installs-on-connect). |
| `content-dir` | string | `.` | Directory holding the app and receiving the manifest. |
| `connect-branch-prefix` | string | `connect-` | Target branch is `<prefix><base>`. |
| `auth` | string | `app` | Push identity for `connect-*`. `app`: GitHub App token + protected `environment` (locked `connect-*` via App-on-bypass). `deploy-key`: SSH deploy key + protected `environment` (locked `connect-*` via key-on-bypass, least setup). `token`: the workflow's own `GITHUB_TOKEN`, no App/key/environment/secrets (unprotected `connect-*`). See [Auth modes](#auth-modes). |
| `environment` | string | `connect` | Consumer-side protected environment holding the App or deploy-key credentials (`auth: app` and `deploy-key`). |

Secrets: `APP_ID` / `APP_PRIVATE_KEY` (the deploy GitHub App) are
required in `app` mode; `DEPLOY_KEY` (the SSH private key) is required in
`deploy-key` mode; `token` mode needs none. The caller's `permissions:`
differ by mode (`contents: read` for `app` and `deploy-key`, `contents:
write` for `token`) — see [Auth modes](#auth-modes).

### Example with inputs

```yaml
jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@main
    with:
      coverage-threshold: 80
      lintr-exclusions: |
        vignettes/foo.qmd
        vignettes/bar.qmd
    secrets:
      CODECOV_TOKEN: ${{ secrets.CODECOV_TOKEN }}
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

## What's included

- **Lint** with a canonical lintr config (`object_name_linter = NULL`) — PR gate
- **Smoke test** — single-platform R CMD check — PR gate
- **pkgdown-dev** — `pkgdown::build_site(devel = TRUE)`, artifact upload, no deploy — PR gate; for a package with a script `docs`, the site holds its TypeScript reference, and the job checks the site's links — see [TypeScript reference](#typescript-reference)
- **Coverage** via `covr::package_coverage()` + codecov, optional threshold — PR gate; Codecov merges it with the TypeScript coverage of the `typescript` job
- **Docs freshness** — regenerate `man/` + `NAMESPACE` with the roxygen2 version pinned in `DESCRIPTION` (`Config/roxygen2/version`, or legacy `RoxygenNote`) and fail on drift — PR gate
- **TypeScript gates** — an audit of the lockfile, which waits out the `min-release-age` of a fix, the package's `typecheck`, `lint`, `test` and `build` scripts, an upload of the tests' coverage to Codecov, and a check that the build leaves `inst/` as committed — PR gate, off unless `typescript-dir` is set — see [TypeScript gates](#typescript-gates)
- **Daily lockfile audit** — `npm audit` of the lockfile of each caller that sets `typescript-dir`, every day, with one issue per advisory, failing where the `typescript` job fails a pull request — see [Daily lockfile audit](#daily-lockfile-audit)
- **Full check** — 3-platform matrix (macOS, Windows, Ubuntu oldrel) — merge-queue gate, plus Ubuntu devel on every push to a labelled release PR, and at the queue too with `image` — see [Release mode](#release-mode)
- **Reverse-dependency checks** against configurable downstream packages — merge-queue gate, plus an informational tier that reports to the pull request without gating — see [Informational downstreams](#informational-downstreams)
- **CRAN pre-submission checks** — AddressSanitizer, UndefinedBehaviorSanitizer, valgrind, `rchk` and the Suggests-free build in the R-hub containers, plus a CRAN-style reverse dependency check, on every push to a labelled release PR — see [Release mode](#release-mode)
- **Mechanical release checks** — the checklist half of a release, gated on every push to a labelled release PR instead of ticked by hand: three-component version, no dev-version pins, no `Remotes`, `NEWS.md` shape, real vignette titles, a `\value` on every documented function, and a README current with its source. Reports spelling, URL and `--as-cran` findings alongside without gating on them — see [`release-gate.yaml`](#release-gateyaml--mechanical-release-checks-optional)
- **pkgdown deploy** — site build + deploy to GitHub Pages on push to `main`, via the `gh-pages` branch or, with `deploy: actions`, straight from Actions; on push to `js-state`, deploy under `dev/` via the `gh-pages` branch — see [The site of `js-state` under `dev/`](#the-site-of-js-state-under-dev)
- **Superseded runs cancelled** — a push to a pull request cancels the `ci`, `release` and `release-gate` runs still checking the commit it replaces, and pkgdown builds take turns so the newest lands last — see [Superseded runs](#superseded-runs)
- **Prebuilt image** — with `image: true`, the Ubuntu jobs of `ci.yaml`, the legs of `revdep.yaml`, the site build of `pkgdown.yaml`, the checks of `release-gate.yaml` and the `revdeps` job of `release.yaml` run in an image built every day, which holds R, their tools and the system and R packages that the repos it is built for depend on, so that they call apt only for a system package it lacks — see [Prebuilt image](#prebuilt-image)
- **Pinned Quarto** — jobs that install Quarto (any package holding a `.qmd`) pass an explicit version instead of the action's `release` default, which resolves the version through an unretried `curl` to quarto.org and has twice killed a green run — see [Quarto pin](#quarto-pin)
- **Hard-dependency resolution on `lint` and `docs`** — neither job runs the suite or builds a site, so both skip the `Suggests` closure and the 125 MB Chromium that a `chromote` / `shinytest2` suggestion drags in — see [Suggests on the lint and docs jobs](#suggests-on-the-lint-and-docs-jobs)
- **parse-deps** — pin a downstream revdep ref via a `` ```deps `` block in the PR body, read fresh when the merge queue runs revdep
- **connect-deploy** — pull-mode Posit Connect deploys: regenerate the manifest in the merge queue and publish it to a `connect-*` branch Connect polls — separate reusable workflow

### Quarto pin

Quarto reaches a job through `setup-r-dependencies`, which installs it
for any package holding a `.qmd`. Left at its `release` default, that
install resolves the version at job time by piping an unretried curl of
`https://quarto.org/docs/download/_download.json` into `jq`; under
`pipefail` any hiccup from quarto.org kills the step and takes an
otherwise-green run with it. An explicit version skips the lookup and
goes straight to the release asset, which the action fetches with
`wget` (20 retries by default).

The version lives in a `QUARTO_VERSION` workflow-level `env` in
`ci.yaml`, `pkgdown.yaml`, `revdep.yaml` and `release-gate.yaml` — bump
the four together. The `release-gate.yaml` pin is reached only by a
repository whose README is a `.qmd`; every other package installs no
Quarto there at all.
The image that `image.yaml` builds takes its Quarto from the pin in `ci.yaml`, so it follows a bump at its next build.
This is the Quarto that builds every consumer's vignettes, so treat a
bump as a deliberate toolchain change rather than routine upkeep.
Windows is exempt: quarto-actions installs through scoop there and
never performs the lookup, so the `check` matrix leaves that leg on the
default.

### TypeScript gates

A package with client code, in strict TypeScript or in JS checked
through `// @ts-check`, turns on the `typescript` job by setting
`typescript-dir` to the directory of its `package.json`, `.` for one at
the repository root:

```yaml
jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@main
    with:
      typescript-dir: .
```

The job installs R and the package's hard dependencies first, as `lint`
does, since the JS a package builds against ships inside its R
dependencies, such as blockr.core's types. Then it installs Node 24 and
the package's npm dependencies from its lockfile with `npm ci`, and runs
`npm run typecheck`, `npm run lint`, `npm test` and `npm run build` in
that directory. The scripts are the package's own, so the job assumes
their names and nothing of the tools behind them. Each runs once
`npm ci` has succeeded, so one run reports every gate that fails.

Only the steps that install the R dependencies get the token in `BLOCKR_PAT`.
The steps that run npm and the package's scripts run code from every package in the lockfile, so they run without it.
For the same reason, the checkout leaves no token in the clone.
By default, `actions/checkout` writes the job's token into the git config of the clone, where any later step can read it.

Before `npm ci` installs anything, `npm audit --package-lock-only` checks the lockfile against the advisories that the npm registry serves.
The job looks at each advisory rated high or critical, and at each that marks a release as compromised, whatever its severity.
Advisories rated moderate or low show in the log without failing the job.
The job then runs `npm ci --no-audit --ignore-scripts`.
By default, `npm ci` audits the packages as well, but it reports only after the install, and it never fails the job.

The advisory of a compromised release carries CWE-506, Embedded Malicious Code, as those of chalk 5.6.1 and debug 4.4.2 do.
The advisory of debug 4.4.2 is rated high, not critical.
So the job finds a compromised release by its CWE, whatever the severity of its advisory.
Such a release fails the job before `npm ci` installs it.
The package's scripts need `npm ci`, so they do not run either.

Any other advisory lets `npm ci` and the scripts run.
The job then decides at its last step, by comparing the lockfile of the pull request with the one of its base branch:

| The advisory | The job |
| --- | --- |
| Is in the lockfile of the pull request, and not in that of the base branch | Fails |
| Is in both, and its first fixed version is younger than the `min-release-age` of the package's `.npmrc` | Warns, and gives the time when that version passes the `min-release-age` |
| Is in both, and its first fixed version passed the `min-release-age` | Fails |
| Is in both, and no release fixes it | Fails |
| Has an issue in this repository that is closed as not planned | Skips it |

The `min-release-age` holds a new release out of the lockfile for its first days.
An advisory is often published together with the release that fixes it, so the job waits for that release as npm does.
Once the release passes the `min-release-age`, a plain `npm update` takes the fix, and the job fails until a pull request does that.
To take the fix sooner, see [Taking a fix early](#taking-a-fix-early).
The first fixed version comes from the [GitHub advisory database](https://github.com/advisories), and its publish time from `npm view <package> time`, since `npm audit` does not account for the `min-release-age`.
For a lockfile that holds several versions of a package, the job decides for each version.

The audit step gets the job's token, which can only read.
With it, the step downloads the lockfile of the base branch, and reads the issues of this repository and the advisory database.
Outside a pull request there is no base branch, and the audit judges every advisory as one that the base branch holds.

An advisory published after the lockfile was committed is in both lockfiles.
Once its fix passes the `min-release-age`, it fails the next pull request, whatever that pull request changes.
To replace such a version, run `npm audit fix --package-lock-only`.
It updates the lockfile without installing anything.

With `--ignore-scripts`, no install script runs, neither one of a dependency nor one of the package itself.
An install script runs code that its package ships, and the job needs none.
The flag also skips a script that the package approves in the `allowScripts` field of its `package.json`.
A package that needs the install script of a dependency runs it from one of its own scripts, with `npm rebuild <dependency>`.
Pre- and post-scripts of the scripts that the job runs, such as `pretest`, still run.

R CMD check and CRAN run no Node, so a package that builds its modules
commits what the build writes to `inst/`. The job fails when the build
leaves `inst/` other than committed, and names the files it changed,
added or removed. A package that writes its modules in JS has no build
step and needs no `build` script.

The tests write their coverage as LCOV to `coverage/lcov.info` in that directory.
Vitest, Jest and c8 write their reports to `coverage/`, and their `lcov` reporter names the file `lcov.info`.
Every package that runs the job reports its coverage, so the job fails when the tests pass without writing the file.
Otherwise the job uploads the file to Codecov under the flag `typescript`.
The `coverage` job uploads the R coverage under the flag `r`, and both uploads name the head commit of the pull request.
So Codecov merges them into one report, and shows the coverage of each language beside the total.
As for the `coverage` job, a refusal or an outage at Codecov leaves the job green.

With Vitest, a package adds `@vitest/coverage-istanbul` to its `devDependencies`, at the version of `vitest`, and turns coverage on in `vitest.config.ts`:

```ts
export default defineConfig({
  test: {
    coverage: {
      enabled: true,
      provider: "istanbul",
      reporter: ["text", "lcov"],
      include: ["srcts/**/*.{ts,tsx}"],
    },
  },
});
```

Istanbul adds its counters only to the files that `include` names.
Vitest's default provider, V8, counts all the code that runs in the test process.
In blockr.core, the slowest build test runs TypeScript's compiler, and under V8 it took 51.5 s of its 60 s timeout, against 5.2 s without coverage.
The `lcov` reporter writes `coverage/lcov.info`, which Vitest's default reporters do not.
By default, Vitest reports only the files that the tests import, so `include` names all the sources.
A file that no test imports then counts as uncovered.
The package also adds `coverage/` to `.gitignore` and to the ignores of its linter, and `^coverage$` to `.Rbuildignore`.
The `lcov` reporter also writes an HTML report with scripts there.
After a local `npm test`, a lint of the whole package, such as `eslint .`, would read those scripts.

Like `lint`, the job runs on pull requests only. A caller that turns it
on adds `ci / typescript` to its required checks; for every other caller
it reports as skipped, which satisfies a required check.

Node stays on the 24 LTS line, which the `ubuntu-latest` image caches,
so `setup-node` neither resolves a version over the network nor
downloads one, for the reason given under [Quarto pin](#quarto-pin).
Bump it deliberately.
A bump changes every `setup-node` step in the workflows here, the ones for the [prebuilt image](#prebuilt-image) included.

#### Taking a fix early

A pull request takes a fix before it passes the `min-release-age` with `npm update`, run in the package's directory.
For cross-spawn, the command is:

```sh
npm update cross-spawn --min-release-age-exclude=cross-spawn
```

The exemption sits on the command line alone, and the pull request commits the lockfile.
Then `npm ci` installs the fixed version from the lockfile, and a later `npm install` keeps it.
A plain `npm update` puts the vulnerable version back while the fix is younger than the `min-release-age`.
The job then fails on the advisory, as one that the pull request brings in.

A `min-release-age-exclude` in the package's `.npmrc` fails the job.
The exemption of npm names a whole package, so a committed one would let every later release of that package skip the `min-release-age`.

#### Skipping an advisory

The daily audit opens one issue per advisory in this repository, labelled `npm-audit`, as [Daily lockfile audit](#daily-lockfile-audit) describes.
Closing that issue as not planned, with the reason in a comment, makes the job and the daily audit skip the advisory.
Reopening the issue undoes that.
The advisory of a compromised release cannot be skipped.

#### Daily lockfile audit

The `audit.yaml` workflow audits the lockfile of each caller every day, with `npm audit --package-lock-only`.
The audit checks the versions in the lockfile against the advisories that the npm registry serves, and installs nothing.
An advisory can be published after a version entered a lockfile, and a check that runs with each pull request sees it only at the next one.
Dependabot alerts read only the default branch, and the callers hold their lockfiles on `js-state`.

The callers are the public repositories of the organisation whose workflows on `js-state` or `main` set `typescript-dir`.
So a repository joins the audit when it turns the job on, without an edit to this repository.
The lockfile of a caller is the `package-lock.json` in its `typescript-dir`, and the `.npmrc` beside it gives the `min-release-age`.

The audit judges each advisory as the `typescript` job judges one that the base branch holds too.
So the run fails on a compromised release, on an advisory whose first fixed version passed the `min-release-age`, and on one that no release fixes.
An advisory whose first fixed version is younger than the `min-release-age` leaves the run green.
The job summary lists each advisory with the repository, the branch, the package and its version, and with what the `typescript` job does about it.
A lockfile that the workflow cannot download or audit fails the run too, and so does finding no caller at all.
GitHub sends the notification of a failed scheduled run to whoever last changed the workflow's schedule ([docs](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)).

The audit keeps one issue per advisory in this repository, labelled `npm-audit`.
The issue lists the repositories, branches and versions that the advisory affects, the first fixed version with the time when it passes the `min-release-age`, and the command that takes the fix early.
The audit updates the issue every day, and closes it as completed once no lockfile holds a version that the advisory affects.
It reopens the issue when the advisory comes back.
It leaves an issue closed as not planned alone, unless the advisory is of a compromised release.
While a lockfile cannot be downloaded or audited, the audit closes no issue, since the advisories of that lockfile would look gone.
So the workflow needs `issues: write`.
On a pull request, it writes no issue, and the job summary lists what it would write.

### TypeScript reference

A package documents its TypeScript on its pkgdown site through two npm scripts of the `package.json` at the root of its repository.
The script `docs` writes the TypeScript reference as pages under `vignettes/articles/`, and pkgdown builds those pages into articles of the site.
The script `linkcheck` checks the links of the built site.
The scripts of blockr.core, from [blockr.core#888](https://github.com/BristolMyersSquibb/blockr.core/issues/888), are the model.
There, `docs` runs TypeDoc with `typedoc-plugin-markdown`, and `linkcheck` runs linkinator over the articles under `docs/`, anchors included.

The `pkgdown-dev` job of `ci.yaml` and the `pkgdown` job of `pkgdown.yaml` look for the script `docs`.
With one, they install Node 24 and the npm dependencies, and run `npm run docs` just before pkgdown builds the site.
After the build, they run `npm run linkcheck`.
TypeDoc's warnings fail `docs`, and a broken link fails `linkcheck`.
Either failure fails the job, so `pkgdown.yaml` deploys no site with a broken link.
The `pkgdown-dev` job checks the links after it uploads the site, so the site of a failed check can be downloaded.
The jobs build the site of a package without the script `docs` as before.

The scripts run the code of npm packages, TypeDoc and its plugins among them.
So, as in the `typescript` job, only the steps that install the R dependencies get the token in `BLOCKR_PAT`, and the checkout leaves no token in the clone.
The steps of a job share its runner, though, and a step there can use `sudo` to read the job's tokens from memory.
In `pkgdown.yaml`, the `pkgdown` job therefore builds the site with a token that can only read.
The job `deploy-branch`, which runs no code of npm packages, then pushes the site to `gh-pages`.
The token in `BLOCKR_PAT` stays within reach of that code, in these jobs as in the `typescript` job.
That is one more reason to give it only the read access that [Secrets](#secrets) describes.
Before `npm ci --no-audit --ignore-scripts` installs anything, the jobs audit the lockfile as the `typescript` job does.
Where the audit fails a job for an advisory that is not of a compromised release, the `pkgdown-dev` job fails at its last step, after it uploads the site, and the `pkgdown` job deploys no site.
The pre-scripts of `docs` and `linkcheck` still run.
In `predocs`, a package installs the types that it builds against, as it does before its other scripts.
A package that builds against blockr.core installs core's types there with `blockr.core::install_js_types()`.
TypeDoc reads those types, as the compiler does.

### Prebuilt image

The Ubuntu jobs install R, their tools and their system packages with apt from an Ubuntu archive mirror while they run.
From 14 to 19 November 2026, a job stalled on that mirror in 46 of the 238 pull request runs of blockr.core, blockr.dock and blockr.assistant.
A stalled job spent 19.5 minutes on setup at the median, against 1.8 for the others ([#101](https://github.com/BristolMyersSquibb/blockr.ci/issues/101)).

A caller that sets `image` runs those jobs in an image instead.
The `image.yaml` workflow builds it every day and pushes it to `ghcr.io/bristolmyerssquibb/blockr.ci`.

```yaml
jobs:
  ci:
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/ci.yaml@main
    with:
      image: true
```

The image holds R, Pandoc, Quarto at the [pinned version](#quarto-pin), Google Chrome, qpdf, ghostscript, devscripts, git, rsync and the GitHub CLI.
It also holds the R packages that the repos it is built for depend on, together with the packages that the workflows with a job in the image add, and the system packages of all of these.
The build works out both lists each time it runs.
The repos are the public repos of the organisation whose `js-state` branch holds a DESCRIPTION, so a repo joins with that branch and leaves without it.
Only public repos count, because the image is public, and it holds what the package of each repo depends on.
The extra packages are the `any::` refs and the `needs:` values of those workflows, together with pkgdepends, roxygen2 and sessioninfo, which steps of blockr.ci install themselves.
A workflow counts when one of its `container:` lines names the image, so a workflow that takes the input joins the list without an edit.
When the build finds no repo, or no such workflow, it fails, and the image of the day before stays.
There is one image per R version, tagged `release`, `oldrel-1` and `devel`.
The pull request jobs take the image of `r-version`, so `r-version` must be empty, `release`, `oldrel-1` or `devel`.
The `check` matrix runs its oldrel-1 and R-devel legs in the images of those versions.
Its macOS and Windows legs run as before, because a job container needs a Linux runner.

The image holds none of the packages of the organisation, not even one that another of them depends on, as blockr.dock depends on blockr.core.
A package counts as one of the organisation's when a public repo of the organisation has the same name.
This holds for every public repo, archived or not, and with a `js-state` branch or without.
The build installs these packages with the rest, and with them what they depend on.
Then it removes these packages again.
A copy in the image would be as old as the build, and every job would hold it, whether the job's package needs it or not.
The package blockr.core runs the plugins of every installed package.
So a stale copy of blockr.dock in the image failed a vignette of blockr.core.
The failed vignette got [BristolMyersSquibb/blockr.core#785](https://github.com/BristolMyersSquibb/blockr.core/pull/785) ejected from the merge queue ([#116](https://github.com/BristolMyersSquibb/blockr.ci/issues/116)).
A job installs the packages of the organisation that its own package needs, through `install-deps`, and holds no others.

P3M has no binaries for R-devel on Ubuntu 26.04, so the image of `devel` builds every R package from source.
On 20 November 2026, its build job took 20 minutes, against 6 for each of the other two.
No pull request waits for that build.
In that image, the R-devel leg builds only what the image lacks.
So the leg runs at the merge queue again, as it did before [#95](https://github.com/BristolMyersSquibb/blockr.ci/issues/95).
The leg then checks against R-devel as of the build, which is at most a day old ([#106](https://github.com/BristolMyersSquibb/blockr.ci/issues/106)).

The `revdep.yaml` workflow takes the same input.
With it, the legs of both tiers run in the image tagged `release`, the R version they also run on without the image.
Besides the steps that the next paragraph names, a leg in the image skips its two Quarto steps, since the image holds Quarto at the pinned version.
The other jobs of the workflow, `matrix`, `revdep-all` and `report`, install no R, so they run as before.

```yaml
  revdep:
    if: github.event_name == 'merge_group'
    uses: BristolMyersSquibb/blockr.ci/.github/workflows/revdep.yaml@main
    with:
      revdep-strict: |
        BristolMyersSquibb/blockr.dock@js-state
      image: true
    secrets:
      BLOCKR_PAT: ${{ secrets.BLOCKR_PAT }}
```

The `pkgdown.yaml`, `release-gate.yaml` and `release.yaml` workflows take the input too.
In `pkgdown.yaml`, it runs the `pkgdown` job in the image tagged `release`.
That job builds the site, and in the `branch` mode it pushes the site as well.
In `release-gate.yaml`, it runs the `gate`, `docs` and `soft` jobs in that image.
In `release.yaml`, it runs the `revdeps` job in that image.
That job counts the reverse dependencies on CRAN.
Their other jobs install no R, or run on platforms of their own, so they run as before.

In the image, a job skips `setup-r`, `setup-pandoc` and `setup-r-dependencies`, and the `install-deps` action takes their place:

1. It resolves the dependencies with pak, as `setup-r-dependencies` does.
2. It asks dpkg which of their system packages the image lacks.
3. It installs the R packages that the image lacks, and a branch that `Remotes` names when it moved since the build.
   The image holds no package of the organisation, so `install-deps` installs those that the job's package needs.
   Like `setup-r-dependencies`, it keeps the packages already installed, so a job uses the CRAN versions of the image, which are at most a day old.

When no system package is missing, pak installs with its system requirements switched off, and the job never calls apt.
Then pak no longer looks the system packages up, so its log lists them all as missing, below the line of `install-deps` that says the image holds them.
Left on, pak would run `apt-get update`, and on CI it would reinstall every system package that the lockfile names, installed or not.
When some are missing, the job warns and lets pak install those, and only those.
So a repo that adds a dependency with a new system package keeps working, and its jobs install that package with apt until the image holds it.

The image also keeps the rules with which pak maps the system requirements of R packages to system packages, as the build fetched them.
It sets `R_PKG_CACHE_DIR`, so that pak finds the rules in a job, which runs with a `HOME` of its own.
Within a day of the build, pak uses them without a refresh.
When a refresh fails, pak falls back to them rather than to the older copy that it bundles, which can name a system package that the image lacks.
The build fails when pak kept no rules.

The image holds no Node, but the runner image preinstalls it.
On the runner, the tests of a package find that Node.
In the image, a test that needs npm finds none and skips.
The job then passes without running the test.
Three tests of blockr.core call npm through `install_js_types()`, and they skipped that way ([#124](https://github.com/BristolMyersSquibb/blockr.ci/issues/124)).
So in the image, `setup-node` puts Node 24 on the `PATH` in each job that runs the tests.
These are `smoke`, `coverage` and the Ubuntu legs of `check` in `ci.yaml`, the legs of `revdep.yaml`, and the `soft` job of `release-gate.yaml`.
In a container job, `setup-node` takes Node from the tool cache that the runner mounts into the container, so it downloads nothing.
By default, `setup-node` turns on a cache of npm when the `package.json` names npm as its package manager.
The tests need no such cache, so the step turns it off.

Ubuntu's base image has only the locale `C.UTF-8`, but the runner has `en_US.UTF-8` as well.
On the runner, `withr::local_collate("en_US.UTF-8")` sets that locale for a test.
Without the locale, the call only warns, and the test runs in the collation of C.
A test of blockr.dock checks the order of a print under `en_US.UTF-8`, and in the image it ran in the collation of C, where it checks nothing ([#128](https://github.com/BristolMyersSquibb/blockr.ci/issues/128)).
So the image generates `en_US.UTF-8` as well.
Both `LANG` and `LC_ALL` stay `C.UTF-8`, as on the runner.
The build fails when R in the image cannot set that locale.

Before it pushes an image, `image.yaml` resolves the dependencies of each of those repos in that image, and fails when any of their system packages is missing.
It keeps the six newest untagged builds, so a job can still be pointed at one of them by its digest.

The package is created on the first push, possibly as private.
An owner of the organisation then makes it public once, under the package's settings, so that callers in other organisations pull it without credentials.

## Connect deployment setup

`connect-deploy.yaml` ships only the reusable workflow body. The
configuration below is one-time settings on the deployment repo. Two
layers are load-bearing for security — the `connect-*` ruleset and the
protected environment — and both are explained in full.

### How it works

Connect periodically polls each git-backed content item (default every
15 minutes) and redeploys when the watched branch advances, including
when a PR merges into it. The watched directory must contain a
`manifest.json`, which pins the package set, the R version, and the
content metadata Connect restores from.

For each source branch (`main`, `test`) the workflow maintains a derived
branch `connect-<source>` carrying the app tree plus the regenerated
`manifest.json`. Connect watches the `connect-*` branches, never the
source branches. The manifest is generated and committed from the
`merge_group` job, and `connect-*` is writable by exactly one identity —
the deploy GitHub App.

1. A PR is opened against a source branch. The repo's own validation
   (lint, etc.) runs on `pull_request` and gates queueing.
2. `connect-deploy` runs on `pull_request` as a no-op success, so the PR
   is mergeable, and does its real work only on `merge_group`.
3. Approved + green → added to the merge queue.
4. In the queue, the job checks out the queue ref, derives the target
   `connect-<base>` from `merge_group.base_ref`, sets up R, installs the
   app's dependencies, runs `writeManifest()`, commits, and force-pushes
   to `connect-<base>` using the App token.
5. If that job fails the PR is ejected; otherwise the merge completes and
   Connect picks up `connect-<base>` on its next poll.

Writing from the queue is deliberate: the queue serialises, so
`connect-*` writes never race, and "ejected" is equivalent to "the
commit failed". Keep real validation on the `pull_request` side (or use
batch size 1) so no other check can eject a PR after the push.

### Required-check topology

Each required check does real work in exactly one event and reports a
cheap success in the other, so nothing double-runs:

- The repo's validation (lint, etc.): real on `pull_request`, gated to
  skip on `merge_group` with `if: github.event_name == 'pull_request'`.
- `connect-deploy`: no-op on `pull_request`, real on `merge_group`.

A skipped required check counts as **passed** by the merge queue — that
is what makes the symmetry work, and it is also a footgun: a publish step
skipped on `merge_group` by a too-broad `if` would let the queue merge
having deployed nothing. The workflow guards against this with an
aggregator `guard` job that asserts the publish actually ran. List
`connect-deploy / guard` (not `connect-deploy / deploy`) in the required
checks.

### Auth modes

The `auth` input picks which token pushes `connect-*`. It only chooses
the *pusher*; it cannot enforce whether `connect-*` is locked — that is a
repo-side ruleset the workflow can't reach. So each mode must be paired
with the matching `connect-*` protection, and that pairing is the
consumer's responsibility.

**`app` (default).** Mint a short-lived token from a dedicated GitHub App
and push with it. The caller declares `permissions: contents: read` so
its ambient `GITHUB_TOKEN` stays read-only — the App token does the
write. Pair with the locked `connect-*` ruleset, App, and environment
described below.

**`deploy-key`.** Push `connect-*` over SSH with a repo deploy key. Like
`app`, the key does the write, so the caller declares `permissions:
contents: read`. It gives the same locked-`connect-*` guarantee as the
App — a deploy key is a first-class ruleset bypass actor — with the least
setup (no App to register or install), at the cost of a long-lived key
(manual rotation, no auto-expiry), one per repo, granting repo-wide write
(still constrained by branch rules, so it cannot touch a protected
`main`). Pair with a `connect-*` ruleset that bypasses the deploy key.

**`token`.** Push `connect-*` with the workflow's own `GITHUB_TOKEN` — no
App, no environment, no secrets — and declare `permissions: contents:
write`. For a repo that can't provision a bypass-able identity (an EMU
org where App creation is gated, deploy keys are disabled, fine-grained
PATs are policy-capped), this is the only way to run the pipeline. Pair
with an **unprotected** `connect-*`: anyone with repo write — or any pull
request's own workflow — can then push `connect-*` and thereby deploy, so
integrity rests **entirely** on the *source* branch being protected.
`connect-*` is a derived artifact, and nothing technically guarantees it
only ever holds a build of the source.

The caller's `permissions:` are load-bearing, and they differ by mode
because the *pusher* differs: `token` mode pushes with the ambient
`GITHUB_TOKEN`, so its caller grants `contents: write`; `app` and
`deploy-key` push with the App token / SSH key, so the ambient token only
needs `contents: read`. The reusable workflow itself declares **no**
`permissions:` — a reusable workflow may not request *more* than its
caller grants, so a fixed `contents: write` in the workflow would make
GitHub reject every `read`-granting caller (`app`, `deploy-key`) with a
`startup_failure` before any job runs. Declaring none defers to the
caller, so each mode grants exactly what it needs. Set the caller's
`permissions:` explicitly per the examples — an omitted block falls back
to the repo default, which may not match the mode.

The `connect-*` ruleset and environment sections below apply to both
locked modes (**`app`** and **`deploy-key`**); the GitHub App and deploy
key sections are the per-mode identity setup. In `token` mode you skip
all of them and leave `connect-*` unprotected.

### The `connect-*` ruleset

A single repository ruleset targeting `connect-*`:

- Enable **Restrict creations**, **Restrict updates**, **Restrict
  deletions** — each means "only bypass actors may create / update /
  delete the matching ref".
- Bypass list: the deploy identity only — the App in `app` mode or the
  deploy key in `deploy-key` mode — mode **Always allow** (it pushes
  directly; it does not open PRs).

Nobody but that identity can create, update (including force-push), or
delete any `connect-*` branch. One ruleset covers every derived branch;
adding a source branch later needs no ruleset change.

### Deploy identity — a dedicated GitHub App

In `app` mode, use a dedicated GitHub App (installed in
`BristolMyersSquibb`, `contents: write`), **not** the ambient
`GITHUB_TOKEN` (available to every workflow, so any PR-added workflow
could push) and **not** a PAT (long-lived, broad, burns a seat). The
workflow mints a short-lived installation token via
`actions/create-github-app-token`; the caller declares `permissions:
contents: read` so its ambient `GITHUB_TOKEN` stays read-only. Put the
App on the `connect-*` ruleset bypass.

### Deploy identity — a deploy key

In `deploy-key` mode, generate an `ed25519` keypair, add the **public**
half to the deployment repo as a deploy key with write access, store the
**private** half as the `DEPLOY_KEY` environment secret, and add the
deploy key to the `connect-*` ruleset bypass. `actions/checkout`'s
`ssh-key` input writes the key, points the remote at SSH, and seeds
`known_hosts`, so the push authenticates over SSH and the publish step
stays auth-agnostic. The trade-off vs the App: the key is long-lived
(rotate it manually) and repo-scoped, not a short-lived per-run token.

### Environment scoping — the second layer

Store the deploy credential — the App ID and private key in `app` mode,
or `DEPLOY_KEY` in `deploy-key` mode — as **environment** secrets on a
protected environment (`connect`), not as repo secrets. Set its
deployment-branch policy to allow the queue refs the publisher runs on:
`gh-readonly-queue/main/*` (and `gh-readonly-queue/test/*`, one per
source branch). Environment secrets are released only to jobs that
reference the environment and pass its rules, so only the `merge_group`
publisher can use the credential.

This is the accepted credential-scoping tradeoff: because the queue ref
is `gh-readonly-queue/<base>/*`, the environment must allow that ref
pattern rather than just the source branch. A PR only reaches the queue
after approval and PR checks — the same human gate as merging.

Net: the deploy identity is the only one that can write `connect-*`
(ruleset), and the only thing that can act as it is the queue publisher
(environment). Both layers are load-bearing.

### Source-branch protection + merge queue

Each source branch (`main`, `test`) is fully protected — PR required, no
bypass, no direct push — with a merge queue enabled and the merge method
left as **merge commit**. Required status checks: the repo's validation
plus `connect-deploy / guard`. Connect watches `connect-main` /
`connect-test`, never the source branches.

### Declaring the deploy app's dependencies

The deploy directory is structured like an R package — no `renv`, no
committed lockfile. A `DESCRIPTION` declares runtime dependencies under
`Imports`; the workflow installs them with
`r-lib/actions/setup-r-dependencies` and runs `writeManifest()`.
`rsconnect` is build-time tooling the workflow installs; keep it out of
the `DESCRIPTION`.

`writeManifest()` records a package only when the app's own code
references it. So:

- **Required deps** go in `Imports` — always shipped.
- **Optional two-path deps** (a `requireNamespace()` graceful-degradation
  path) go in `Suggests` — still shipped, because the code names them.
- A package the app **never names** — a transitive / UX-only dep — is
  not auto-detected. Keep it in `Suggests` (so it installs) and add a
  top-level `dependencies.R` containing `requireNamespace("pkg")`, which
  the manifest scanner reads. The helper is scan-only; Connect runs the
  app, not loose scripts.
- **Dev/check tooling** (`testthat`, …) stays in `Suggests` for `R CMD
  check` and is also listed in `Config/Needs/tests`, which the guard
  subtracts so it is neither deployed nor flagged.

After `writeManifest()`, the `check-suggests` action fails the deploy if
a deploy-optional `Suggests` package (Suggests minus `Config/Needs/tests`
minus base packages) is absent from the manifest, with a pointer to the
`requireNamespace()` / `dependencies.R` fix — so a missing optional dep
can't silently never reach Connect. A worked fixture lives at
`.github/actions/tests/fixtures/connect-app`.

### Binary installs on Connect

`writeManifest()` records, per package, the repository Connect restores
from and the platform the package was built for. If that repository is a
*source* repository — or the recorded build platform doesn't match
Connect's — Connect compiles the whole closure from source: slow, and a
hard failure for any package needing a toolchain Connect lacks (e.g. a
Rust package with no `rustc`).

So the deploy job builds the manifest on the **target platform**. It runs
in a fixed `rockylinux:8` container — Rocky 8 is ABI-compatible with RHEL
8, and PPM serves both under the `centos8` slug — installs R from Posit's
centos-8 build, and installs deps from the centos8 PPM. Every package then
records a centos8 binary: `RemotePkgPlatform`
`x86_64-pc-linux-gnu-rocky-8.9`, `RemoteRepos` and `Repository` the
`centos8` URL, `Built` the centos8 R. A RHEL 8.6 Connect restores those
binaries directly, no compiler needed.

Two details keep the recorded URL a *binary* URL:

- The deploy installs from, and records, the `repos` input — the centos8
  PPM (`…/__linux__/centos8/<snapshot>`). RHEL 8.x → `centos8` (there is
  no `rhel8`); RHEL 9 → `rhel9`.
- `writeManifest` runs with renv's PPM rewrite off
  (`RENV_CONFIG_PPM_ENABLED=FALSE`), so renv keeps the literal
  `__linux__/centos8` URL instead of genericising it to a distro-less
  source URL.

The platform is fixed, not a knob — the container image and the disabled
genericisation are correctness properties of a RHEL deploy. To pin
versions, set `repos` to a dated centos8 snapshot, and pick an `r-version`
that PPM publishes centos8 binaries for and that Connect has installed.

### Bootstrap (one-time, manual)

Out of scope for the workflow, done once when wiring up a deployment:
create the Connect content item, point it at the repo + `connect-<base>`
branch + `content-dir`, and configure the Connect-side git read
credential and poll frequency. The first `connect-<base>` branch may need
seeding by one manual queue run before Connect is wired up.

### Footguns

- **The environment must allow `gh-readonly-queue/<base>/*`**, not just
  the source branch, or the publisher cannot reach the credential it
  needs (the App key or the deploy key) in `app` / `deploy-key` mode.
- **No `pull_request_target`** in the deployment repo: it runs on the
  base ref with a PR's context and can satisfy a branch-scoped
  environment, leaking its secrets. The caller pattern here uses plain
  `pull_request`; keep it that way.
- **Runner OS need not match Connect's OS.** The manifest pins package
  versions and the PPM repo URL; Connect restores against that URL with
  its own platform via PPM content negotiation. Only the R version and
  package versions must be resolvable on Connect — pick `r-version` from
  Connect's available Rs.

## Dependency resolution

Non-CRAN dependencies (e.g. other blockr.\* packages, or anything that lives only on GitHub) are declared the standard R way: a `Remotes:` field in `DESCRIPTION`.

```
Package: blockr.dock
Imports:
    blockr.core,
    g6R
Remotes:
    BristolMyersSquibb/blockr.core,
    cynkra/g6R
```

`r-lib/actions/setup-r-dependencies` reads `Remotes:` directly, and so does `pak::local_install()` on a contributor's laptop — CI behavior is exactly what you get locally, no central registry, no implicit overrides.

### Suggests on the lint and docs jobs

The `lint` and `docs` jobs resolve hard dependencies only — `Depends`, `Imports`, `LinkingTo`. The other four (`smoke`, `coverage`, `pkgdown-dev`, and the merge-queue `check` matrix) run the test suite or build the site, so they keep resolving everything. Neither `lintr::lint_package()` nor `roxygen2::roxygenise()` needs the `Suggests` closure, and for a package that suggests `chromote` or `shinytest2` that closure also pulls a 125 MB Chromium from `ppa:xtradeb/apps` which the job never launches — `chromote` picks up the runner image's Google Chrome first.

A package that does need a suggested package at lint or roxygen time declares it in `Config/Needs/lint` or `Config/Needs/roxygenize`; both jobs already pass those fields through to `setup-r-dependencies` as `needs:`. Two cases come up in practice.

**Roxygen packages and roclets.** The `docs` job loads whatever `Roxygen: list(packages = ...)` names, along with the package behind any `pkg::roclet` entry. A missing one aborts `roxygenise()` with `there is no package called ...`, so declare it:

```
Config/Needs/roxygenize: roxy.shinylive
```

**Packages that a `library()` call makes lintr resolve.** The `lint` job covers `tests/`, `vignettes/` and `inst/` alongside `R/`. Where a file both calls `library(pkg)` and assigns a function, `object_usage_linter()` resolves `pkg` to list its exports; an uninstalled one yields a `Could not find exported symbols` lint, which fails the job under `LINTR_ERROR_ON_LINT`. A file carrying a `library()` call but defining no function — a stock `tests/testthat.R`, say — never triggers it.

```
Config/Needs/lint: shinytest2
```

Either field is inert while a package still resolves everything, so it can land ahead of the workflow change rather than alongside it.

### Per-PR revdep refs

The deps block in a PR body controls which ref of each revdep gets checked out for the **revdep job** — nothing else. It is not a mechanism for overriding forward dependencies; those belong in `Remotes:` in `DESCRIPTION`.

````markdown
```deps
BristolMyersSquibb/blockr.dag#111
BristolMyersSquibb/blockr.ai@my-feature-branch
```
````

Each line is `owner/repo@branch` or `owner/repo#PR-number`, naming the downstream's repository as `revdep-strict` or `revdep-info` lists it. The matching revdep job checks out that ref instead of the default branch, or instead of the branch that the list's entry names.

That job runs the code it checks out with `BLOCKR_PAT` in its environment, so an entry can only point it at code already in the downstream repository: after `@` one of its branches, after `#` one of its pull requests opened from a branch of that same repository. An entry naming another repository, a pull request from a fork, or a SHA, tag or `refs/…` path after `@` fails the job with the entry named. To check against a contributor's fork, push the branch to the downstream repository and name it there.

`parse-deps` validates each entry against the package's `DESCRIPTION`: if a deps-block entry's package name appears in `Imports`/`Depends`/`LinkingTo`/`Suggests`/`Remotes`, parse-deps fails with a pointer to `Remotes:`. This catches the common mistake of trying to use the deps block to swap in a dev branch of a forward dep.

The revdep job runs only in the merge queue, and it reads the deps block fresh from the PR body each time the queue runs. To change which ref gets checked out, edit the block and re-enqueue — there is no separate re-run trigger.

### Example

You're working on `blockr.dock` and need the revdep job to test against an in-progress PR on `blockr.dag`:

1. Open your PR on `blockr.dock`. The configured `revdep-strict` input includes `BristolMyersSquibb/blockr.dag`, so the revdep job runs against `blockr.dag`'s default branch by default.
2. To pin it to a specific PR, add to the PR body:

   ````markdown
   ```deps
   BristolMyersSquibb/blockr.dag#111
   ```
   ````

3. When the PR is enqueued, the merge-queue revdep job reads the block and checks out `blockr.dag` PR #111 head instead of the default branch.
4. To point at a different PR later, edit the block and re-enqueue.

To override a forward dep (e.g. test against an in-progress `blockr.core` branch), edit `Remotes:` in `DESCRIPTION` instead:

```
Remotes:
    BristolMyersSquibb/blockr.core@my-feature-branch
```

## Secrets

- `BLOCKR_PAT` (optional) — GitHub token the workflows only read with: pak resolves and downloads GitHub-hosted dependencies with it, and `revdep.yaml` also checks out the downstream and looks up its branches and pull requests. A fine-grained token with read-only access to public repositories is therefore enough, and buys the higher API rate limit. For a private dependency or revdep downstream, add its repository to the token with Contents: read-only, which covers all of these reads. A private downstream in `revdep-info` also needs Actions: read-only, so the report can read the downstream's own workflow runs; without it, the report says they could not be read. Falls back to `GITHUB_TOKEN` if not set, which is sufficient for public repos.
- `CODECOV_TOKEN` — for coverage uploads
