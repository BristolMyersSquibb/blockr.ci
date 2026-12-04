#!/usr/bin/env Rscript
# Fail if downlit linked a code span of a client guide to R's help.
#
# When pkgdown builds the site, downlit links some inline code spans to the
# help pages of R functions.
# It links a span that holds an R call without arguments, such as `open()`,
# to the help page of the function of that name.
# It finds that function in the package, in an attached package or in base R.
# The pages that pkgdown builds from sources under vignettes/articles/ are
# the client guides and the TypeScript reference.
# A span there names a function or a method of the package's client.
# So a link from such a span to a help page of base R is wrong.
#
# The site's pkgdown.yml lists each article by the path of its source under
# vignettes/, without the extension, and gives the article's page.
# So the articles whose names start with articles/ are the client guides and
# the TypeScript reference.
# The vignettes, the sources in vignettes/ itself, are about R, so the script
# leaves their links to R's help alone.
#
# The help pages of base R sit on rdrr.io under /r/.
# The script leaves out a span that names its package, such as
# `base::open()`, since its author asked for R's function.
# An author's link around a span wraps the code element, as <a><code>, and
# downlit writes its link inside the element, as <code><a>.
# So the search does not find an author's link.
#
# Env vars (set by action.yaml):
#   SITE_DIR : the directory that pkgdown built the site into

site_dir <- Sys.getenv("SITE_DIR")
meta_path <- file.path(site_dir, "pkgdown.yml")

if (!file.exists(meta_path)) {
  writeLines(
    sprintf(
      "::error::check-help-links: '%s' holds no pkgdown.yml. %s",
      site_dir,
      "Pass the directory that pkgdown built the site into."
    )
  )
  quit(status = 1L)
}

help_links <- function(page) {

  html <- xml2::read_html(file.path(site_dir, page))
  links <- xml2::xml_find_all(
    html,
    "//code/a[starts-with(@href, 'https://rdrr.io/r/')]"
  )
  span <- xml2::xml_text(links)
  help <- xml2::xml_attr(links, "href")
  keep <- !grepl("::", span, fixed = TRUE)

  sprintf("%s: downlit links the span `%s` to %s", page, span[keep], help[keep])
}

articles <- unlist(yaml::read_yaml(meta_path)[["articles"]])
pages <- file.path("articles", articles[grepl("^articles/", names(articles))])
found <- unlist(lapply(pages, help_links))

if (length(found)) {
  writeLines(
    c(
      sprintf("::error::%s", found),
      "",
      paste(
        "The package downlit links a code span that holds an R call without",
        "arguments to the help page of an R function of that name."
      ),
      paste(
        "On these pages, each such span names a function or a method of the",
        "client, so its link is wrong."
      ),
      paste(
        "Put the span in a link to what it names, as",
        "[`open()`](typescript/Store.html#storeopen), since downlit leaves a",
        "span in a link alone."
      ),
      paste(
        "If the span means R's function, name the function's package, as",
        "`base::open()`."
      )
    )
  )
  quit(status = 1L)
}

writeLines(
  sprintf(
    "check-help-links: OK (pages built from vignettes/articles/: %d)",
    length(pages)
  )
)
