# Tests for add_data() — custom data enrichment via backbone matching

setup_mock_backend <- function() {
  # Pin a per-test hermetic data dir holding only a wfo mock on disk, so the
  # default backbone (backbone = NULL) resolves to exactly wfo regardless of any
  # data-dir state another test file leaves in the option. Scoped to the calling
  # test_that() block. The same mock is cached, which ensure_backbone() prefers.
  vtr_path <- mock_backbone_vtr()
  dd <- tempfile("dd_adddata_")
  dir.create(file.path(dd, "wfo", "latest"), recursive = TRUE, showWarnings = FALSE)
  file.copy(vtr_path, file.path(dd, "wfo", "latest", "wfo.vtr"))
  withr::local_options(list(taxify.data_dir = dd), .local_envir = parent.frame())
  be <- wfo_backend()
  set_backbone_path(be$name, vtr_path)
  be
}

# ---- Basic join ----

test_that("add_data joins a data.frame by accepted_id", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)

  traits <- data.frame(
    species = c("Quercus robur", "Pinus sylvestris"),
    height  = c(30, 25),
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species", verbose = FALSE)
  expect_true("height" %in% names(enriched))
  expect_equal(enriched$height, c(30, 25))
})


test_that("add_data resolves synonyms to same accepted_id", {
  setup_mock_backend()
  # taxify result uses accepted name
  result <- taxify("Quercus robur", verbose = FALSE)

  # External data uses the synonym
  traits <- data.frame(
    species = "Quercus pedunculata",
    dbh     = 1.2,
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species", verbose = FALSE)
  expect_equal(enriched$dbh, 1.2)
})


test_that("add_data returns NA for unmatched rows", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Nonexistus imaginus"), verbose = FALSE)

  traits <- data.frame(
    species = "Quercus robur",
    height  = 30,
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species", verbose = FALSE)
  expect_equal(enriched$height[1L], 30)
  expect_true(is.na(enriched$height[2L]))
})


test_that("add_data keeps the source column type when nothing overlaps", {
  setup_mock_backend()
  # result species and data species both match the backbone but are disjoint,
  # so the joined column is all-NA -- it must still be numeric, not logical.
  result <- taxify("Pinus sylvestris", verbose = FALSE)

  traits <- data.frame(
    species = "Quercus robur",
    height  = 30,
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species", verbose = FALSE)
  expect_true("height" %in% names(enriched))
  expect_type(enriched$height, "double")
  expect_true(all(is.na(enriched$height)))
})


# ---- Grouped join ----

test_that("add_data grouped join pivots on accepted_id", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)

  # Quercus pedunculata is a synonym of Quercus robur: the grouped join must
  # resolve it to the same accepted_id as the accepted-name row in result.
  traits <- data.frame(
    species = c("Quercus pedunculata", "Pinus sylvestris"),
    country = c("AT", "DE"),
    status  = c("native", "invasive"),
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species",
                       group_col = "country", verbose = FALSE)
  expect_true(all(c("status_AT", "status_DE") %in% names(enriched)))
  # Q. robur (row 1) enriched via the Q. pedunculata synonym, in AT.
  expect_equal(enriched$status_AT[1L], "native")
  expect_true(is.na(enriched$status_AT[2L]))
  # Pinus sylvestris (row 2) in DE.
  expect_equal(enriched$status_DE[2L], "invasive")
  expect_true(is.na(enriched$status_DE[1L]))
})


test_that("add_data(group_col, groups = NA) does not error", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)

  traits <- data.frame(
    species = c("Quercus robur", "Quercus robur", "Pinus sylvestris"),
    country = c("AT", "DE", "AT"),
    status  = c("native", "invasive", "native"),
    stringsAsFactors = FALSE
  )

  expect_error(
    enriched <- add_data(result, traits, species_col = "species",
                         group_col = "country", groups = NA, verbose = FALSE),
    NA
  )
  # groups = NA asks for the rows without a group; there are none, so the single
  # status column is created and left NA rather than erroring.
  expect_true("status" %in% names(enriched))
})


# ---- Column selection ----

test_that("add_data respects cols argument", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(
    species = "Quercus robur",
    height  = 30,
    dbh     = 1.2,
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species",
                       cols = "height", verbose = FALSE)
  expect_true("height" %in% names(enriched))
  expect_false("dbh" %in% names(enriched))
})


# ---- Column collision ----

test_that("add_data prefixes colliding columns", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  # "family" already exists in taxify output
  traits <- data.frame(
    species = "Quercus robur",
    family  = "custom_family",
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species", verbose = FALSE)
  expect_true("data_family" %in% names(enriched))
  # Original family column untouched
  expect_equal(enriched$family, "Fagaceae")
  expect_equal(enriched$data_family, "custom_family")
})


# ---- Duplicate handling ----

test_that("add_data warns on exact duplicate rows", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(
    species = c("Quercus robur", "Quercus robur"),
    height  = c(30, 30),
    stringsAsFactors = FALSE
  )

  expect_warning(
    enriched <- add_data(result, traits, species_col = "species",
                         verbose = FALSE),
    "duplicate"
  )
  expect_equal(enriched$height, 30)
})


test_that("add_data errors on conflicting duplicate rows", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(
    species = c("Quercus robur", "Quercus robur"),
    height  = c(30, 35),
    stringsAsFactors = FALSE
  )

  expect_error(
    add_data(result, traits, species_col = "species", verbose = FALSE),
    "different trait values"
  )
})


test_that("add_data errors when synonyms create conflicting duplicates", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  # Two names that resolve to the same accepted_id with different values
  traits <- data.frame(
    species = c("Quercus robur", "Quercus pedunculata"),
    height  = c(30, 35),
    stringsAsFactors = FALSE
  )

  expect_error(
    add_data(result, traits, species_col = "species", verbose = FALSE),
    "different trait values"
  )
})


# ---- Auto-detection ----

test_that("add_data auto-detects species column", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)

  traits <- data.frame(
    site_id   = c("A", "B"),
    taxon     = c("Quercus robur", "Pinus sylvestris"),
    height    = c(30, 25),
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, verbose = FALSE)
  expect_true("height" %in% names(enriched))
  expect_equal(enriched$height, c(30, 25))
})


test_that("auto-detect fails with informative error when no column matches", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(
    code  = "QR001",
    value = 42,
    stringsAsFactors = FALSE
  )

  expect_error(
    add_data(result, traits, verbose = FALSE),
    "auto-detect|species_col"
  )
})


# ---- File readers ----

test_that("add_data reads a CSV file via vectra", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  tmp_csv <- tempfile(fileext = ".csv")
  on.exit(unlink(tmp_csv), add = TRUE)

  write.csv(
    data.frame(species = "Quercus robur", height = 30,
               stringsAsFactors = FALSE),
    tmp_csv, row.names = FALSE
  )

  enriched <- add_data(result, tmp_csv, species_col = "species",
                       verbose = FALSE)
  expect_equal(enriched$height, 30)
})

test_that("add_data reads a .vtr file", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  tmp_vtr <- tempfile(fileext = ".vtr")
  on.exit(unlink(tmp_vtr), add = TRUE)

  vectra::write_vtr(
    data.frame(species = "Quercus robur", height = 30,
               stringsAsFactors = FALSE),
    tmp_vtr
  )

  enriched <- add_data(result, tmp_vtr, species_col = "species",
                       verbose = FALSE)
  expect_equal(enriched$height, 30)
})

test_that("add_data reads a SQLite file", {
  skip_if_not_installed("DBI")
  skip_if_not_installed("RSQLite")
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  tmp_db <- tempfile(fileext = ".sqlite")
  on.exit(unlink(tmp_db), add = TRUE)

  traits_df <- data.frame(species = "Quercus robur", height = 30,
                          stringsAsFactors = FALSE)
  con <- DBI::dbConnect(RSQLite::SQLite(), tmp_db)
  DBI::dbWriteTable(con, "traits", traits_df)
  DBI::dbDisconnect(con)

  enriched <- add_data(result, tmp_db, species_col = "species",
                       table = "traits", verbose = FALSE)
  expect_equal(enriched$height, 30)
})

test_that("add_data errors on SQLite without table argument", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  tmp_db <- tempfile(fileext = ".sqlite")
  on.exit(unlink(tmp_db), add = TRUE)
  file.create(tmp_db)

  expect_error(
    add_data(result, tmp_db, species_col = "species", verbose = FALSE),
    "table argument is required"
  )
})

test_that("add_data errors on unsupported file format", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  tmp <- tempfile(fileext = ".parquet")
  on.exit(unlink(tmp), add = TRUE)
  file.create(tmp)

  expect_error(
    add_data(result, tmp, verbose = FALSE),
    "Unsupported file format"
  )
})


# ---- Enrichment metadata ----

test_that("add_data records the table apart from the published datasets", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(
    species = "Quercus robur",
    height  = 30,
    stringsAsFactors = FALSE
  )

  enriched <- add_data(result, traits, species_col = "species",
                       verbose = FALSE)
  meta <- attr(enriched, "taxify_meta")
  expect_equal(meta$user_data[[1L]]$name, "traits")
  expect_equal(meta$user_data[[1L]]$n_matched, 1L)
  # cite() and taxify_lock() read enrichments as published datasets.
  expect_null(meta$enrichments)
})


# ---- Input validation ----

test_that("add_data errors on missing species_col", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(species = "Quercus robur", height = 30,
                       stringsAsFactors = FALSE)

  expect_error(
    add_data(result, traits, species_col = "nonexistent", verbose = FALSE),
    "not found in data"
  )
})


test_that("add_data errors on missing cols", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  traits <- data.frame(species = "Quercus robur", height = 30,
                       stringsAsFactors = FALSE)

  expect_error(
    add_data(result, traits, species_col = "species",
             cols = "nonexistent", verbose = FALSE),
    "not found in data"
  )
})


test_that("add_data errors on non-taxify input", {
  expect_error(
    add_data(data.frame(x = 1), data.frame(y = 2), verbose = FALSE),
    "accepted_id"
  )
})


test_that("add_data errors on empty data", {
  setup_mock_backend()
  result <- taxify("Quercus robur", verbose = FALSE)

  expect_error(
    add_data(result, data.frame(species = character(0)),
             species_col = "species", verbose = FALSE),
    "0 rows"
  )
})


# ---- Backbone-qualified join key (#61) and grouped conflict rule (#64) ----

# A result whose rows were matched by different backbones, without opening any.
two_backbone_result <- function() {
  df <- empty_taxify_result(c("itis", "gbif"))[0, ]
  df <- df[rep(NA_integer_, 1L), ]
  df$input_name    <- "Quercus robur"
  df$matched_name  <- "Quercus robur"
  df$accepted_name <- "Quercus robur"
  df$accepted_id   <- "7"
  df$backbone      <- "itis"
  rownames(df) <- NULL
  df
}

mock_data_match <- function(backbone, accepted_id, accepted_name) {
  force(backbone); force(accepted_id); force(accepted_name)
  function(x, ...) {
    data.frame(input_name = x, backbone = backbone, accepted_id = accepted_id,
               accepted_name = accepted_name, stringsAsFactors = FALSE)
  }
}

test_that("add_data never joins equal ids issued by different backbones", {
  x <- two_backbone_result()
  traits <- data.frame(species = "Pinus sylvestris", height = 25)
  local_mocked_bindings(
    taxify = mock_data_match("gbif", "7", "Pinus sylvestris"))
  out <- add_data(x, traits, species_col = "species", verbose = FALSE)
  expect_true(is.na(out$height))
})

test_that("add_data joins a taxon matched by another backbone through its accepted name", {
  x <- two_backbone_result()
  traits <- data.frame(species = "Quercus pedunculata", height = 30)
  local_mocked_bindings(
    taxify = mock_data_match("gbif", "99", "Quercus robur"))
  out <- add_data(x, traits, species_col = "species", verbose = FALSE)
  expect_equal(out$height, 30)
})

test_that("grouped add_data refuses conflicting values within a group", {
  x <- two_backbone_result()
  grouped <- data.frame(species = c("Quercus robur", "Quercus robur"),
                        region = c("AT", "AT"), status = c("native", "alien"))
  local_mocked_bindings(taxify = mock_data_match("itis", "7", "Quercus robur"))
  expect_error(
    add_data(x, grouped, species_col = "species", cols = "status",
             group_col = "region", verbose = FALSE),
    "within one 'region' group")

  agree <- data.frame(species = c("Quercus robur", "Quercus robur", "Quercus robur"),
                      region = c("AT", "AT", "DE"),
                      status = c("native", "native", "alien"))
  expect_warning(
    out <- add_data(x, agree, species_col = "species", cols = "status",
                    group_col = "region", verbose = FALSE),
    "1 duplicate rows")
  expect_equal(out$status_AT, "native")
  expect_equal(out$status_DE, "alien")
})

# ---- Factor columns and the default column set ----

test_that("add_data joins factor columns by label, never by integer code", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)

  traits <- data.frame(
    species = factor(c("Pinus sylvestris", "Quercus robur")),
    habit   = factor(c("evergreen", "deciduous"),
                     levels = c("evergreen", "deciduous")),
    region  = factor(c("AT", "DE"))
  )

  flat <- add_data(result, traits, species_col = "species", cols = "habit",
                   verbose = FALSE)
  expect_equal(as.character(flat$habit), c("deciduous", "evergreen"))

  wide <- add_data(result, traits, species_col = "species", cols = "habit",
                   group_col = "region", verbose = FALSE)
  expect_equal(as.character(wide$habit_DE), c("deciduous", NA))
  expect_equal(as.character(wide$habit_AT), c(NA, "evergreen"))
})

test_that("add_data keeps the type of factor and date columns", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris", "Rosa canina"),
                   verbose = FALSE)
  size <- c("small", "tall", "giant")
  traits <- data.frame(
    species = factor(c("Pinus sylvestris", "Quercus robur")),
    size    = factor(c("tall", "small"), levels = size, ordered = TRUE),
    seen    = as.Date(c("2020-05-01", "2021-06-02")),
    region  = factor(c("AT", "DE"), levels = c("DE", "AT"))
  )

  # The species column is auto-detected among factors too.
  flat <- add_data(result, traits, verbose = FALSE)
  expect_equal(flat$size, factor(c("small", "tall", NA), levels = size,
                                 ordered = TRUE))
  expect_equal(flat$seen, as.Date(c("2021-06-02", "2020-05-01", NA)))
  expect_equal(levels(flat$region), c("DE", "AT"))

  wide <- add_data(result, traits, species_col = "species",
                   group_col = "region", verbose = FALSE)
  expect_equal(grep("^size_", names(wide), value = TRUE),
               c("size_AT", "size_DE"))
  expect_equal(wide$size_DE, factor(c("small", NA, NA), levels = size,
                                    ordered = TRUE))
  expect_equal(wide$seen_AT, as.Date(c(NA, "2020-05-01", NA)))

  # A group that one of the columns lacks leaves that column's type alone.
  wide$size_AT <- NULL
  long <- taxify_long(wide)
  expect_equal(long$size[long$region == "DE"], wide$size_DE)
  expect_true(all(is.na(long$size[long$region == "AT"])))
  expect_s3_class(long$seen, "Date")

  # A checklist joins membership, the group column itself.
  member <- add_data(result, traits[c("species", "region")],
                     species_col = "species", group_col = "region",
                     verbose = FALSE)
  expect_equal(as.character(member$region_AT), c(NA, "AT", NA))
})

test_that("add_data(group_col) does not join the group column as a trait", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris", "Rosa canina"),
                   verbose = FALSE)

  traits <- data.frame(
    species = c("Quercus robur", "Quercus robur", "Pinus sylvestris"),
    country = c("AT", "DE", "AT"),
    status  = c("native", "alien", "native"),
    stringsAsFactors = FALSE
  )

  wide <- add_data(result, traits, species_col = "species",
                   group_col = "country", verbose = FALSE)
  expect_true(all(c("status_AT", "status_DE") %in% names(wide)))
  expect_false(any(c("country_AT", "country_DE") %in% names(wide)))

  # Every long row carries its group, the rows without a value included.
  long <- taxify_long(wide)
  expect_equal(nrow(long), 6L)
  expect_false(anyNA(long$country))
  expect_equal(long$country, rep(c("AT", "DE"), each = 3L))
  expect_equal(long$status, c("native", "native", NA, "alien", NA, NA))
})

test_that("add_data(group_col) joins a species and group checklist as membership", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)
  checklist <- data.frame(species = c("Quercus robur", "Quercus robur",
                                      "Pinus sylvestris"),
                          country = c("AT", "DE", "AT"))

  wide <- add_data(result, checklist, species_col = "species",
                   group_col = "country", verbose = FALSE)
  expect_equal(wide$country_AT, c("AT", "AT"))
  expect_equal(wide$country_DE, c("DE", NA))
  named <- add_data(result, checklist, species_col = "species",
                    group_col = "country", cols = "country", verbose = FALSE)
  expect_equal(named$country_DE, wide$country_DE)

  long <- taxify_long(wide)
  expect_equal(long$country, c("AT", "AT", "DE", "DE"))
  expect_equal(long$data_country, c("AT", "AT", "DE", NA))
  expect_equal(nrow(taxify_long(wide, drop_na = TRUE)), 3L)

  one <- add_data(result, checklist[2L, ], species_col = "species",
                  group_col = "country", verbose = FALSE)
  expect_equal(taxify_long(one)$data_country, c("DE", NA))

  expect_error(add_data(result, checklist["species"], species_col = "species",
                        verbose = FALSE), "No trait columns")
  expect_error(add_data(result, checklist, species_col = "species",
                        group_col = "region", verbose = FALSE),
               "group_col 'region' not found")
})

test_that("add_data(groups = \"all\") reports the rows that have no group", {
  setup_mock_backend()
  result <- taxify(c("Quercus robur", "Pinus sylvestris"), verbose = FALSE)
  traits <- data.frame(species = c("Quercus robur", "Quercus robur",
                                   "Pinus sylvestris"),
                       country = c("AT", NA, "DE"),
                       status  = c("native", "alien", "native"))
  join <- function(...) add_data(result, traits, species_col = "species",
                                 group_col = "country", verbose = FALSE, ...)

  expect_warning(out <- join(), "1 row\\(s\\) of data have no 'country' value")
  expect_equal(out$status_AT, c("native", NA))
  expect_equal(out$status_DE, c(NA, "native"))

  expect_no_warning(join(groups = "AT"))
  expect_no_warning(both <- join(groups = c("AT", NA)))
  expect_equal(both$status_NA, c("alien", NA))
})
