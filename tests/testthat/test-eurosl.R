# EuroSL: a backbone whose classification is a parent-linked tree, so
# upstream() and downstream() reach its aggregates and sections.

local_eurosl_example <- function(env = parent.frame()) {
  old <- options(taxify.data_dir = taxify_example_data(), taxify.offline = TRUE)
  withr::defer(options(old), envir = env)
  taxify_clear_cache()
  skip_if_not(file.exists(file.path(taxify_example_data(), "eurosl", "latest",
                                    "eurosl.vtr")),
              "eurosl example backbone missing")
}

test_that("eurosl is a taxon backbone with no fixed kingdom", {
  reg <- taxify:::.backbone_registry()
  row <- reg[reg$name == "eurosl", ]
  expect_identical(row$code, "taxon")
  expect_true(is.na(row$fixed_kingdom))
  expect_s3_class(taxify:::eurosl_backend(), "taxify_backend")
})

test_that("a synonym resolves to its EuroSL accepted name", {
  local_eurosl_example()
  r <- taxify("Achillea lanulosa", backbone = "eurosl", verbose = FALSE)
  expect_identical(r$accepted_name, "Achillea millefolium")
  expect_identical(r$backbone, "eurosl")
})

test_that("upstream() walks the parent links through the aggregate", {
  local_eurosl_example()
  u <- upstream("Achillea millefolium", backbone = "eurosl", verbose = FALSE)
  expect_identical(u$name, c("Plantae", "Compositae", "Achillea",
                             "Achillea millefolium aggr."))
  expect_identical(u$rank, c("unranked", "family", "genus",
                             "species aggregate"))
  agg <- upstream("Achillea lanulosa", backbone = "eurosl",
                  to = "species aggregate", verbose = FALSE)
  expect_identical(agg$name, "Achillea millefolium aggr.")
  expect_identical(agg$accepted_name, "Achillea millefolium")
})

test_that("downstream() lists the members of an aggregate and of a section", {
  local_eurosl_example()
  d <- downstream("Achillea millefolium agg.", backbone = "eurosl",
                  verbose = FALSE)
  expect_setequal(d$name, c("Achillea millefolium", "Achillea collina"))
  expect_identical(unique(d$parent_rank), "species aggregate")

  s <- downstream("Galium sect. Leiogalium", backbone = "eurosl",
                  verbose = FALSE)
  expect_setequal(s$name, c("Galium album", "Galium mollugo"))
  expect_identical(unique(s$parent_rank), "section")
})

test_that("downstream() of a genus still reads the genus column", {
  local_eurosl_example()
  d <- downstream("Achillea", backbone = "eurosl", downto = "any",
                  verbose = FALSE)
  expect_setequal(d$name, c("Achillea millefolium aggr.",
                            "Achillea millefolium", "Achillea collina"))
  expect_identical(unique(d$parent_rank), "genus")
})
