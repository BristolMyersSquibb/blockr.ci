#!/usr/bin/env bats

setup() {
  load 'test_helper/bats-support/load'
  load 'test_helper/bats-assert/load'

  SCRIPT="$BATS_TEST_DIRNAME/../remove-help-links/remove-help-links.R"
  cd "$BATS_TEST_TMPDIR"
  export SITE_DIR=docs
  export PKGDOWN_OBJECT_FILE="$BATS_TEST_TMPDIR/pkgdown.rds"

  # The script reads only the site's directory from the object, unless the
  # site holds llms.txt.
  Rscript -e 'saveRDS(list(dst_path = Sys.getenv("SITE_DIR")), Sys.getenv("PKGDOWN_OBJECT_FILE"))'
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

@test "a span that downlit linked to rdrr.io: the link goes, the span stays" {
  write_page articles/client.html <<'EOF'
<p>Then <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code> opens the board.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 1 link to rdrr.io from 1 page"
  assert_output --partial "  articles/client.html: 1"

  run cat docs/articles/client.html
  assert_output --partial '<p>Then <code>open()</code> opens the board.</p>'
  refute_output --partial 'rdrr.io'
}

@test "a function of a package without a site, and spans that hold no call: each link to rdrr.io goes" {
  write_page articles/client.html <<'EOF'
<p><code><a href="https://rdrr.io/pkg/foo/man/bar.html" class="external-link">bar()</a></code></p>
<p><code><a href="https://rdrr.io/r/base/Control.html" class="external-link">next</a></code> and <code><a href="https://rdrr.io/r/base/Paren.html" class="external-link">{}</a></code></p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 3 links to rdrr.io from 1 page"

  run cat docs/articles/client.html
  assert_output --partial '<code>bar()</code>'
  assert_output --partial '<code>next</code>'
  assert_output --partial '<code>{}</code>'
  refute_output --partial 'rdrr.io'
}

@test "spans that name their package: their links to rdrr.io stay" {
  write_page articles/client.html <<'EOF'
<p>Then <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">base::open()</a></code> opens a connection, and <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code> opens the board.</p>
<p>Data such as <code><a href="https://rdrr.io/r/datasets/iris.html" class="external-link">datasets::iris</a></code>, with <code><a href="https://rdrr.io/pkg/foo/man/bar.html" class="external-link">foo::bar()</a></code>.</p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 1 link to rdrr.io from 1 page"

  run cat docs/articles/client.html
  assert_output --partial '<p>Then <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">base::open()</a></code> opens a connection, and <code>open()</code> opens the board.</p>'
  assert_output --partial '<p>Data such as <code><a href="https://rdrr.io/r/datasets/iris.html" class="external-link">datasets::iris</a></code>, with <code><a href="https://rdrr.io/pkg/foo/man/bar.html" class="external-link">foo::bar()</a></code>.</p>'
}

@test "an author's link, links to pkgdown sites and a code block: the page stays as it was" {
  write_page articles/client.html <<'EOF'
<p>R's <a href="https://rdrr.io/r/base/connections.html"><code>open()</code></a> opens a connection.</p>
<p>The script calls <code><a href="../reference/install_js_types.html">install_js_types()</a></code>.</p>
<p>A block fails with <code><a href="https://rlang.r-lib.org/reference/abort.html" class="external-link">abort()</a></code>.</p>
<pre class="downlit sourceCode r"><code class="sourceCode R"><span><span class="fu"><a href="https://rdrr.io/r/base/connections.html" class="external-link">open</a></span><span class="op">(</span><span class="va">con</span><span class="op">)</span></span></code></pre>
EOF
  cp docs/articles/client.html before.html

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 0 links to rdrr.io from 0 pages"

  run cmp before.html docs/articles/client.html
  assert_success
}

@test "a page under reference/: left alone" {
  write_page reference/open.html <<'EOF'
<p>See <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code>.</p>
EOF
  cp docs/reference/open.html before.html

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 0 links to rdrr.io from 0 pages"

  run cmp before.html docs/reference/open.html
  assert_success
}

@test "the home page, the news and a page in a folder: each loses its links" {
  write_page index.html <<'EOF'
<p>Use <code><a href="https://rdrr.io/r/base/format.html" class="external-link">format()</a></code>.</p>
EOF
  write_page news/index.html <<'EOF'
<ul><li><code><a href="https://rdrr.io/r/base/stop.html" class="external-link">stop()</a></code> and <code><a href="https://rdrr.io/r/base/warning.html" class="external-link">warning()</a></code></li></ul>
EOF
  write_page articles/typescript/Store.html <<'EOF'
<table><tr><td><code><a href="https://rdrr.io/r/base/apply.html" class="external-link">apply()</a></code></td></tr></table>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 4 links to rdrr.io from 3 pages"
  assert_output --partial "  index.html: 1"
  assert_output --partial "  news/index.html: 2"
  assert_output --partial "  articles/typescript/Store.html: 1"

  run grep -rl 'rdrr.io' docs
  assert_failure
}

@test "a footnote: the link in the footnote's popover goes" {
  write_page articles/client.html <<'EOF'
<p>The board opens.<a class="footnote-ref" tabindex="0" data-bs-toggle="popover" data-bs-content="&lt;p&gt;Through &lt;code&gt;&lt;a href=&quot;https://rdrr.io/r/base/connections.html&quot; class=&quot;external-link&quot;&gt;open()&lt;/a&gt;&lt;/code&gt;.&lt;/p&gt;"><sup>1</sup></a></p>
EOF

  run Rscript "$SCRIPT"
  assert_success
  assert_output --partial "removed 1 link to rdrr.io from 1 page"

  run Rscript -e 'html <- xml2::read_html("docs/articles/client.html"); cat(xml2::xml_attr(xml2::xml_find_first(html, "//a[@data-bs-content]"), "data-bs-content"))'
  assert_output '<p>Through <code>open()</code>.</p>'
}

@test "a site without llms.txt: no Markdown copies" {
  write_page articles/client.html <<'EOF'
<p><code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code></p>
EOF

  run Rscript "$SCRIPT"
  assert_success

  run find docs -name '*.md'
  assert_output ''
}

@test "a site with llms.txt: pkgdown writes the Markdown copies again, without the links" {
  mkdir -p pkg
  printf '%s\n' 'Package: helplinks' 'Title: Tests of remove-help-links' 'Version: 0.1.0' \
    'Description: A package for the tests.' 'License: MIT' > pkg/DESCRIPTION
  printf '%s\n' 'url: https://example.org/helplinks' 'template:' '  bootstrap: 5' > pkg/_pkgdown.yml
  export SITE_DIR=pkg/docs
  Rscript -e 'saveRDS(pkgdown::as_pkgdown("pkg"), Sys.getenv("PKGDOWN_OBJECT_FILE"))'

  write_page index.html <<'EOF'
<p>The package helplinks.</p>
EOF
  write_page articles/client.html <<'EOF'
<p>Then <code><a href="https://rdrr.io/r/base/connections.html" class="external-link">open()</a></code> opens the board.</p>
EOF
  echo '[`open()`](https://rdrr.io/r/base/connections.html)' > pkg/docs/llms.txt

  run Rscript "$SCRIPT"
  assert_success

  run cat pkg/docs/articles/client.md
  assert_output --partial 'Then `open()` opens the board.'
  refute_output --partial 'rdrr.io'

  run cat pkg/docs/llms.txt
  assert_output --partial 'The package helplinks.'
  refute_output --partial 'rdrr.io'
}

@test "an object whose site directory is missing: failure naming the directory" {
  run Rscript "$SCRIPT"
  assert_failure
  assert_output --partial "The site directory docs does not exist."
}
