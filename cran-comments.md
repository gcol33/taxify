## Update of a package on CRAN

taxify 0.7.1 was published on 2026-11-02 and checks OK on all CRAN flavours.
This release adds a backbone (EuroSL), corrects how several forms of name are
read and matched, and corrects how add_data() joins factor and date columns
(see NEWS.md for 0.8.0 to 0.9.2).

The rules on the user data directory introduced in 0.7.0 and 0.7.1 are
unchanged: no backbone is downloaded unless the user asks for it, a refresh
replaces the installed build, and outdated builds that have not been used for
90 days are deleted when the package is loaded.

What is written where:

* Data are downloaded from GitHub Releases into
  `tools::R_user_dir("taxify", "data")`, only on an explicit install or after
  the user confirms. Nothing is written outside that directory and the session
  temp directory, and no download happens at load, check or example time.
* Examples that execute use the bundled example database (a handful of species
  per backbone), read-only inside the package installation. Examples needing a
  full backbone are wrapped in `\dontrun{}`, as are the examples that contact
  GBIF, which additionally need an account.
* Tests run offline against small fixtures in a directory under `tempdir()`.
* Vignettes are precomputed; the chunks that run read only what ships with the
  package, and every chunk that needs a backbone is `eval = FALSE`.

taxifydb is the optional companion package that builds the backbone and
enrichment data from source. It is used strictly conditionally (every call site
guards it with a `requireNamespace()` check that errors with an install
instruction if it is absent), and taxify is fully functional without it by
downloading pre-built data files. It is available from the r-universe
repository declared in `Additional_repositories`
(https://gcol33.r-universe.dev), and the sources are on GitHub
(https://github.com/gcol33/taxifydb).

## Test environments

* Local: Windows 11, R-devel (2026-11-17 r90926 ucrt), R CMD check --as-cran
  --run-donttest with `_R_CHECK_CRAN_INCOMING_CHECK_FILE_URIS_=TRUE`, and
  R_USER_DATA_DIR / R_USER_CACHE_DIR pointed at empty directories (still empty
  afterwards). The tests ran in a second check of the same tarball.
* win-builder: R-devel (2026-12-27 r91164) and R-release 4.6.2, 1 NOTE each,
  check time under 300 s
* GitHub Actions: Ubuntu (R-devel, release, oldrel-1), Windows and macOS
  (release).

## Reverse dependencies

None.
