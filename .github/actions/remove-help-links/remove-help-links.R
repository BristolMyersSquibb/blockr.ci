#!/usr/bin/env Rscript
# Remove the links that downlit put on code spans and that lead to rdrr.io.
#
# When pkgdown builds the site, downlit links some inline code spans to help
# pages.
# It links a span that holds an R call without arguments, such as `open()`,
# to the help page of the function of that name.
# It finds that function in the package, in an attached package or in base R.
# The help pages of base R are on rdrr.io, and so are those of a package
# without a pkgdown site.
# On a page about the package's client, such a span names a function or a
# method of the client, so a link from it to rdrr.io is wrong.
# So the script removes each link that downlit put on a code span and that
# leads to rdrr.io, and the span keeps its text.
#
# The script keeps the link of a span that names its package, such as
# `base::open()`.
# JavaScript has no operator `::`, so such a span can only be R.
# The script also keeps the links to the package's own reference and to the
# pkgdown sites of other packages, the links in R code blocks and the links
# that an author writes.
# A Markdown link wraps the code element, as <a><code>, while downlit puts
# its link inside the element, as <code><a>.
# The script leaves out the pages under reference/, since pkgdown puts the
# links that an author writes in an Rd file inside the code element too.
# On the other pages, pkgdown moves each footnote into the attribute
# data-bs-content of the footnote's mark, so the script removes the links
# there as well.
#
# If pkgdown wrote a Markdown copy of each page for LLMs, the site holds
# llms.txt.
# The script then has pkgdown write the copies again, from the pages without
# the links.
#
# Env vars (set by action.yaml):
#   PKGDOWN_OBJECT_FILE : a file that holds the object that built the site,
#                         as saveRDS() wrote it

pkg <- readRDS(Sys.getenv("PKGDOWN_OBJECT_FILE"))
site_dir <- pkg[["dst_path"]]

if (!dir.exists(site_dir)) {
  stop("The site directory ", site_dir, " does not exist.", call. = FALSE)
}

remove_rdrr_links <- function(doc) {

  links <- xml2::xml_find_all(
    doc,
    "//code/a[starts-with(@href, 'https://rdrr.io/')][not(contains(., '::'))]"
  )
  code <- xml2::xml_parent(links)
  text <- xml2::xml_text(links)

  xml2::xml_remove(links)
  xml2::xml_text(code) <- text

  length(links)
}

remove_rdrr_links_in_footnotes <- function(html) {

  marks <- xml2::xml_find_all(html, "//*[@data-bs-content]")
  n <- 0L

  for (mark in marks) {

    note <- xml2::xml_attr(mark, "data-bs-content")
    if (!grepl("https://rdrr.io/", note, fixed = TRUE)) {
      next
    }

    doc <- xml2::read_html(note)
    found <- remove_rdrr_links(doc)

    if (found > 0L) {

      body <- xml2::xml_children(xml2::xml_find_first(doc, "//body"))
      xml2::xml_attr(mark, "data-bs-content") <- paste(
        as.character(body, options = character()),
        collapse = "\n"
      )
      n <- n + found
    }
  }

  n
}

remove_page_links <- function(page, site_dir) {

  path <- file.path(site_dir, page)
  html <- xml2::read_html(path, encoding = "UTF-8")
  n <- remove_rdrr_links(html) + remove_rdrr_links_in_footnotes(html)

  if (n > 0L) {
    xml2::write_html(html, path, format = FALSE)
  }

  n
}

pages <- list.files(site_dir, pattern = "[.]html$", recursive = TRUE)
pages <- pages[!startsWith(pages, "reference/")]

removed <- vapply(pages, remove_page_links, integer(1), site_dir = site_dir)
removed <- removed[removed > 0L]

writeLines(
  c(
    sprintf(
      "remove-help-links: removed %d %s to rdrr.io from %d %s",
      sum(removed),
      ngettext(sum(removed), "link", "links"),
      length(removed),
      ngettext(length(removed), "page", "pages")
    ),
    sprintf("  %s: %d", names(removed), removed)
  )
)

if (length(removed) > 0L && file.exists(file.path(site_dir, "llms.txt"))) {
  pkgdown::build_llm_docs(pkg)
}
