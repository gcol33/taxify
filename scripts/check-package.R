#!/usr/bin/env Rscript
# Build the package and run R CMD check outside the checkout.
#
#   Rscript scripts/check-package.R [--out=DIR] [R CMD check arguments]
#   Rscript scripts/check-package.R --as-cran --no-manual
#
# R CMD build copies the whole package directory before it applies
# .Rbuildignore, so check output, libraries and logs kept in an ignored folder
# are copied on every build, and their nested paths can pass the Windows path
# limit. The source built here is a copy of the files git tracks or would add
# (new files included, ignored ones not), and the tarball and taxify.Rcheck are
# written to DIR (default: a new folder in the user's cache directory, kept so
# the logs can be read).

args <- commandArgs(trailingOnly = TRUE)
is_out <- startsWith(args, "--out=")
check_args <- args[!is_out]

slash <- function(p) normalizePath(p, winslash = "/", mustWork = FALSE)
self <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1L])
root <- slash(file.path(dirname(self), ".."))
out <- if (any(is_out)) {
  sub("^--out=", "", args[is_out][1L])
} else {
  file.path(tools::R_user_dir("taxify-check", "cache"),
            format(Sys.time(), "%Y%m%d-%H%M%S"))
}
made <- dir.create(out, recursive = TRUE, showWarnings = FALSE)
out <- slash(out)
if (startsWith(paste0(tolower(out), "/"), paste0(tolower(root), "/"))) {
  if (made) unlink(out, recursive = TRUE)
  stop("--out must be outside the package directory: ", out, call. = FALSE)
}
if (length(list.files(out, all.files = TRUE, no.. = TRUE)) > 0L) {
  stop("--out must be an empty directory: ", out, call. = FALSE)
}

files <- system2("git", c("-C", shQuote(root), "-c", "core.quotepath=off",
                          "ls-files", "--cached", "--others",
                          "--exclude-standard"), stdout = TRUE)
if (!is.null(attr(files, "status")) || length(files) == 0L) {
  stop("git ls-files failed in ", root, call. = FALSE)
}
files <- unique(files[file.exists(file.path(root, files))])
src <- file.path(out, "src", "taxify")
for (d in unique(dirname(files))) {
  dir.create(file.path(src, d), recursive = TRUE, showWarnings = FALSE)
}
copied <- file.copy(file.path(root, files), file.path(src, files),
                    copy.date = TRUE)
if (!all(copied)) {
  stop("Could not copy: ", paste(files[!copied], collapse = ", "),
       call. = FALSE)
}

setwd(out)
r_cmd <- function(...) {
  status <- system2(file.path(R.home("bin"), "R"), c("CMD", ...))
  if (status != 0L) {
    message("R CMD ", ..1, " failed; output in ", out)
    quit(status = 1L)
  }
}
r_cmd("build", "src/taxify")
tarball <- list.files(out, pattern = "^taxify_.*\\.tar\\.gz$")
r_cmd("check", check_args, tarball)
message("Check output: ", file.path(out, "taxify.Rcheck"))
