#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../check-help-links/check-help-links.R"
  cd "$BATS_TEST_TMPDIR"
  export SITE_DIR=docs
}

# The site's pkgdown.yml, with each article that the arguments name, as
# pkgdown lists it: by the path of its source under vignettes/, without the
# extension, and with its page under articles/.
write_meta() {
  mkdir -p "$SITE_DIR"
  {
    echo "pkgdown: 2.2.1"
    if [ "$#" -eq 0 ]; then
      echo "articles: {}"
    else
      echo "articles:"
      for name in "$@"; do
        echo "  $name: ${name#articles/}.html"
      done
    fi
  } > "$SITE_DIR/pkgdown.yml"
}

# A page of the site at the path that the argument gives, with the content
# of its main element from stdin.
write_page() {
  mkdir -p "$(dirname "$SITE_DIR/$1")"
  {
    echo '<!DOCTYPE html>'
    echo '<html><body><main>'
    cat
    echo '</main></body></html>'
  } > "$SITE_DIR/$1"
}

@test "a client guide's span linked to R's help: failure naming the page, the span and the help page" {
  write_meta articles/client
  write_page articles/client.html <<'EOF'
<p>Then <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code> opens the board.</p>
EOF

  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial '::error::articles/client.html: downlit links the span `open()` to https://rdrr.io/r/base/connections.html'
  assert_output --partial '`base::open()`'
}

@test "a span that names its package: success" {
  write_meta articles/client
  write_page articles/client.html <<'EOF'
<p>R's <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">base::open()</a></code> opens a connection.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
}

@test "an author's link around a span: success" {
  write_meta articles/client
  write_page articles/client.html <<'EOF'
<p>R's <a href="https://rdrr.io/r/base/connections.html"><code>open()</code></a> opens a connection.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
}

@test "a vignette's span linked to R's help: success" {
  write_meta get-started
  write_page articles/get-started.html <<'EOF'
<p>The block calls <code><a href="https://rdrr.io/r/base/format.html" class="external-link">format()</a></code>.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "OK (pages built from vignettes/articles/: 0)"
}

@test "links to the package's reference and to another package's site: success" {
  write_meta articles/build-and-tests
  write_page articles/build-and-tests.html <<'EOF'
<p>The script calls <code><a href="../reference/install_js_types.html">install_js_types()</a></code>.</p>
<p>A block fails with <code><a href="https://rlang.r-lib.org/reference/abort.html" class="external-link">abort()</a></code>.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "OK (pages built from vignettes/articles/: 1)"
}

@test "spans that hold no parentheses or no name: failure" {
  write_meta articles/client
  write_page articles/client.html <<'EOF'
<p>The loop goes on with <code><a href="https://rdrr.io/r/base/Control.html" class="external-link">next</a></code>.</p>
<p>The body is <code><a href="https://rdrr.io/r/base/Paren.html" class="external-link">{}</a></code>.</p>
EOF

  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial 'the span `next` to https://rdrr.io/r/base/Control.html'
  assert_output --partial 'the span `{}` to https://rdrr.io/r/base/Paren.html'
}

@test "a page in a folder below articles/: failure naming the page" {
  write_meta articles/typescript/Board-actions
  write_page articles/typescript/Board-actions.html <<'EOF'
<td><code><a href="https://rdrr.io/r/base/apply.html" class="external-link">apply()</a></code></td>
EOF

  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial '::error::articles/typescript/Board-actions.html: downlit links the span `apply()`'
}

@test "a link in an R code block: success" {
  write_meta articles/build-and-tests
  write_page articles/build-and-tests.html <<'EOF'
<pre class="downlit sourceCode r"><code class="sourceCode R"><span><span class="fu"><a href="https://rdrr.io/r/base/connections.html" class="external-link">open</a></span><span class="op">(</span><span class="va">con</span><span class="op">)</span></span></code></pre>
EOF

  run Rscript "$SCRIPT"
  assert_success
}

@test "several pages: every link is listed" {
  write_meta articles/client articles/store get-started
  write_page articles/client.html <<'EOF'
<p><code><a href="https://rdrr.io/r/base/load.html" class="external-link">load()</a></code> and <code><a href="https://rdrr.io/r/base/Log.html" class="external-link">log()</a></code></p>
EOF
  write_page articles/store.html <<'EOF'
<p><code><a href="https://rdrr.io/r/base/get.html" class="external-link">get()</a></code></p>
EOF
  write_page articles/get-started.html <<'EOF'
<p><code><a href="https://rdrr.io/r/base/format.html" class="external-link">format()</a></code></p>
EOF

  run Rscript "$SCRIPT"
  assert_failure
  assert_equal "$(grep -c '^::error::' <<< "$output")" 3
  assert_output --partial 'articles/client.html: downlit links the span `load()`'
  assert_output --partial 'articles/client.html: downlit links the span `log()`'
  assert_output --partial 'articles/store.html: downlit links the span `get()`'
  refute_output --partial 'format()'
}

@test "a site without articles: success" {
  write_meta

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "OK (pages built from vignettes/articles/: 0)"
}

@test "a site in docs/dev/: read from SITE_DIR" {
  export SITE_DIR=docs/dev
  write_meta articles/client
  write_page articles/client.html <<'EOF'
<p><code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code></p>
EOF

  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial '::error::articles/client.html: downlit links the span `open()`'
}

@test "no pkgdown.yml: failure naming the directory" {
  mkdir -p docs

  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial "'docs' holds no pkgdown.yml"
}
