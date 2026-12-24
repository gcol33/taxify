#' Add custom data by taxonomic matching
#'
#' Joins an external data source (CSV file or data.frame) to a [taxify()]
#' result. Species names in the external data are matched through the same
#' backbone(s) used in the original `taxify()` call, and the join is performed
#' on the accepted taxon --- so synonyms in either dataset resolve to the same
#' key. The key is the `accepted_id` together with the backbone that issued it,
#' falling back to `accepted_name` where the two sides were matched by different
#' backbones: backbone IDs are bare integers in most backbones and mean nothing
#' outside the one they came from.
#'
#' @param x A data.frame returned by [taxify()].
#' @param data One of:
#'   - A **data.frame** already in R.
#'   - A **file path** to a `.csv`, `.csv.gz`, `.tsv`, `.tsv.gz`, `.xlsx`,
#'     `.sqlite`/`.db`, or `.vtr` file (read via vectra).
#' @param species_col Character. Name of the column in `data` that contains
#'   species names. If `NULL` (default), auto-detected by matching `head(10)`
#'   of each character column against the backbone.
#' @param table Character. Required when `data` is a SQLite file --- the table
#'   name to read.
#' @param sheet Integer or character. Sheet to read when `data` is an `.xlsx`
#'   file. Default `NULL` (auto-detect the sheet containing species names).
#'   Set explicitly to skip auto-detection.
#' @param start_row Integer. Row where column headers begin in an `.xlsx` file.
#'   Default `NULL` (auto-detect by scanning the first 20 rows for a header
#'   row that produces species name matches). Set explicitly when the layout
#'   is known.
#' @param cols Character vector of column names from `data` to join. If `NULL`
#'   (default), all columns except `species_col` (and `group_col`, when set)
#'   are joined. Where `data` holds nothing but the species and the group column
#'   (a checklist: which species occurs in which country), the group column
#'   itself is joined, so `country_AT` reads `"AT"` for a species listed in AT
#'   and `NA` otherwise.
#' @param group_col Character or `NULL`. Column in `data` that defines groups
#'   (e.g., country codes, regions). When set, the output is pivoted to wide
#'   format with one column per group (e.g., `trait_AT`, `trait_DE`), just
#'   like the built-in grouped enrichments. Use [taxify_long()] to reshape
#'   back to long format. Default `NULL` (flat join, one row per species).
#' @param groups Character vector or `"all"`. Which groups to include when
#'   `group_col` is set. Default `"all"`: every group in `data`. A row whose
#'   group is `NA` belongs to none, so it is left out with a warning; name `NA`
#'   in `groups` to include those rows as a group of their own.
#' @param fuzzy Logical. Enable fuzzy matching for names in `data`.
#'   Default `TRUE`.
#' @param fuzzy_threshold Numeric. Maximum allowed distance for fuzzy matches.
#'   Default `0.2`.
#' @param verbose Logical. Default `TRUE`.
#'
#' @return The input data.frame with additional columns from `data`, joined
#'   via the backbone-resolved accepted taxon. Columns from `data` that collide
#'   with existing columns in `x` are prefixed with `"data_"`. A joined column
#'   keeps the type it has in `data`: a factor keeps its levels and their
#'   order, a date stays a date.
#'
#' @details
#' The workflow:
#' 1. Read `data` (CSV or data.frame).
#' 2. Identify the species column (explicit or auto-detected).
#' 3. Match species names through the same backbone(s) as the original
#'    `taxify()` call, obtaining `accepted_id` for each row.
#' 4. Check for conflicting duplicates: if multiple rows in `data` resolve
#'    to the same accepted name with different values, an error is raised
#'    (with `group_col` set, within each group).
#'    Exact duplicates produce a warning and are deduplicated.
#' 5. Left-join on the accepted taxon.
#'
#' ## Grouped data
#' When `data` has multiple rows per species (e.g., one row per species
#' per country), set `group_col` to produce wide output with suffixed
#' columns. This is the same format as the built-in grouped enrichments.
#'
#' ## Auto-detection
#' When `species_col` is not specified, `add_data()` takes the first 10 rows
#' of each character column and runs them through `taxify()`. The column with
#' the highest match rate is selected. If no column achieves at least 50%
#' matches, an error is raised asking the user to specify `species_col`
#' explicitly.
#'
#' @examples
#' # Runs offline against the bundled example database.
#' old <- options(taxify.data_dir = taxify_example_data())
#'
#' result <- taxify(c("Quercus robur", "Pinus sylvestris"))
#' traits <- data.frame(species = c("Quercus robur", "Pinus sylvestris"),
#'                      height = c(30, 25))
#' result |> add_data(traits, species_col = "species")
#'
#' options(old)
#'
#' @export
add_data <- function(x, data,
                     species_col = NULL,
                     table = NULL,
                     sheet = NULL,
                     start_row = NULL,
                     cols = NULL,
                     group_col = NULL,
                     groups = "all",
                     fuzzy = TRUE,
                     fuzzy_threshold = 0.2,
                     verbose = TRUE) {

  if (!"accepted_id" %in% names(x)) {
    stop("x must have an 'accepted_id' column (from taxify())", call. = FALSE)
  }

  meta <- attr(x, "taxify_meta")
  if (is.null(meta) || is.null(meta$backbone)) {
    stop("x has no taxify_meta -- was it created by taxify()?", call. = FALSE)
  }
  backbone <- meta$backbone

  # ---- Read data ----
  if (is.character(data) && length(data) == 1L) {
    data_label <- basename(data)
    if (!file.exists(data)) {
      stop(sprintf("File not found: %s", data), call. = FALSE)
    }
    ext <- tolower(tools::file_ext(data))
    if (ext %in% c("sqlite", "db")) {
      if (is.null(table)) {
        stop("table argument is required for SQLite files.", call. = FALSE)
      }
      data <- vectra::tbl_sqlite(data, table) |> vectra::collect()
    } else if (ext == "tsv" || (ext == "gz" && grepl("\\.tsv\\.gz$", data, ignore.case = TRUE))) {
      data <- utils::read.delim(data, stringsAsFactors = FALSE, quote = "")
    } else if (ext == "csv" || (ext == "gz" && grepl("\\.csv\\.gz$", data, ignore.case = TRUE))) {
      data <- vectra::tbl_csv(data) |> vectra::collect()
    } else if (ext == "xlsx") {
      if (!requireNamespace("openxlsx2", quietly = TRUE)) {
        stop("Reading .xlsx files requires the openxlsx2 package.\n  Install with: install.packages(\"openxlsx2\")",
             call. = FALSE)
      }
      # Auto-detect sheet and start_row when not specified
      if (is.null(sheet) || is.null(start_row)) {
        detected <- detect_xlsx_layout(data, backbone, sheet = sheet,
                                       start_row = start_row,
                                       species_col = species_col,
                                       verbose = verbose)
        if (is.null(sheet)) sheet <- detected$sheet
        if (is.null(start_row)) start_row <- detected$start_row
        if (is.null(species_col) && !is.null(detected$species_col)) {
          species_col <- detected$species_col
        }
      }
      if (start_row > 1L) {
        data <- openxlsx2::read_xlsx(data, sheet = sheet, start_row = start_row)
      } else {
        data <- vectra::tbl_xlsx(data, sheet = sheet) |> vectra::collect()
      }
    } else if (ext == "vtr") {
      data <- vectra::tbl(data) |> vectra::collect()
    } else {
      stop(sprintf(
        "Unsupported file format '.%s'. Supported: .csv, .csv.gz, .tsv, .tsv.gz, .xlsx, .sqlite, .db, .vtr.\n  For other formats, read into a data.frame first.",
        ext
      ), call. = FALSE)
    }
  } else if (is.data.frame(data)) {
    data_label <- deparse(substitute(data))
    if (nchar(data_label) > 40L) data_label <- "custom data.frame"
  } else {
    stop("data must be a file path or a data.frame", call. = FALSE)
  }

  if (nrow(data) == 0L) {
    stop("data has 0 rows", call. = FALSE)
  }

  # ---- Detect species column ----
  if (is.null(species_col)) {
    species_col <- detect_species_col(data, backbone, verbose = verbose)
  } else {
    if (!species_col %in% names(data)) {
      stop(sprintf("species_col '%s' not found in data. Available: %s",
                   species_col, paste(names(data), collapse = ", ")),
           call. = FALSE)
    }
  }

  if (!is.null(group_col) && !group_col %in% names(data)) {
    stop(sprintf("group_col '%s' not found in data. Available: %s",
                 group_col, paste(names(data), collapse = ", ")),
         call. = FALSE)
  }

  # ---- Select trait columns ----
  if (is.null(cols)) {
    cols <- setdiff(names(data), c(species_col, group_col))
    # Species and group alone are a checklist: membership in the group is the
    # value.
    if (length(cols) == 0L) cols <- setdiff(group_col, species_col)
  } else {
    missing <- setdiff(cols, names(data))
    if (length(missing) > 0L) {
      stop(sprintf("Column(s) not found in data: %s",
                   paste(missing, collapse = ", ")),
           call. = FALSE)
    }
  }
  if (length(cols) == 0L) {
    stop("No trait columns to join (data only has the species column)",
         call. = FALSE)
  }

  # ---- Match data species through the backbone ----
  species_names <- data[[species_col]]
  if (is.factor(species_names)) species_names <- as.character(species_names)
  if (verbose) {
    message(sprintf("Matching %d names from '%s' through %s backbone...",
                    length(species_names), species_col,
                    paste(toupper(backbone), collapse = " + ")))
  }

  data_matched <- taxify_internal(species_names, backbone = backbone,
                         fuzzy = fuzzy, fuzzy_threshold = fuzzy_threshold,
                         verbose = verbose)

  # The join key carries the backbone that produced the id (#61). Backend ids
  # are bare integers in most backbones (GBIF 3244182, ITIS 1227121, WCVP 4), so
  # an id on its own joins a row matched by one backbone onto an unrelated taxon
  # matched by another, and nothing warns. Where the two sides were matched by
  # different backbones the ids are not comparable at all; the accepted name,
  # which is what the two backbones agree on, carries those rows instead.
  data$`.add_data_key`  <- .taxon_key(data_matched$backbone,
                                      data_matched$accepted_id)
  data$`.add_data_name` <- data_matched$accepted_name

  # ---- Drop rows that didn't match ----
  n_data_unmatched <- sum(is.na(data$`.add_data_key`))
  data_joinable <- data[!is.na(data$`.add_data_key`), , drop = FALSE]

  if (nrow(data_joinable) == 0L) {
    if (verbose) {
      message("0 names in data matched the backbone -- no columns added.")
    }
    return(register_user_data(x, data_label, 0L))
  }

  # One lookup key per row of x, resolved once and used by both joins below.
  lookup <- .add_data_lookup(x, data_joinable)

  # ---- Grouped join (species x group -> wide output) ----
  if (!is.null(group_col)) {
    # The frame the shared group fill consumes: one row per (taxon, group),
    # keyed by the same lookup the flat path uses.
    grouped_df <- data.frame(
      lookup_name    = data_joinable$`.add_data_key`,
      .add_data_name = data_joinable$`.add_data_name`,
      data_joinable[, unique(c(group_col, cols)), drop = FALSE],
      stringsAsFactors = FALSE,
      check.names = FALSE
    )

    # Resolve groups (NA-safe: never compare NA against "all"). A group is
    # named by its label, whatever the levels of a factor.
    if (is.factor(groups)) groups <- as.character(groups)
    if (length(groups) == 1L && !anyNA(groups) && groups == "all") {
      groups <- unique(grouped_df[[group_col]])
      if (is.factor(groups)) groups <- as.character(groups)
      groups <- sort(groups)
      groups <- groups[!is.na(groups)]
      n_no_group <- sum(is.na(grouped_df[[group_col]]))
      if (n_no_group > 0L) {
        warning(sprintf(paste0(
          "%d row(s) of data have no '%s' value and are left out. Name NA in ",
          "`groups` to include them."), n_no_group, group_col), call. = FALSE)
      }
    }

    # Build value_cols mapping (identity: output name = source name)
    value_cols <- stats::setNames(cols, cols)

    # Handle column name collisions
    existing_cols <- names(x)
    for (base_col in cols) {
      if (base_col %in% existing_cols) {
        new_name <- paste0("data_", base_col)
        value_cols[base_col] <- base_col
        names(value_cols)[names(value_cols) == base_col] <- new_name
        if (verbose) {
          message(sprintf("Prefixing colliding column '%s' with 'data_'",
                          base_col))
        }
      }
    }

    # Same conflict rule as the flat join, applied within each group: one row
    # per species per group is the grouped contract, so two rows that disagree
    # are as unresolvable here as they are there. Keeping the first silently
    # picked one of two values.
    reports <- lapply(groups, function(g) {
      g_data <- if (is.na(g)) {
        grouped_df[is.na(grouped_df[[group_col]]), , drop = FALSE]
      } else {
        grouped_df[!is.na(grouped_df[[group_col]]) &
                     grouped_df[[group_col]] == g, , drop = FALSE]
      }
      .add_data_dup_report(g_data, cols, key = "lookup_name")
    })
    .add_data_report_dupes(reports, group_col = group_col)

    if (verbose && length(groups) > 1L &&
        is.null(.taxify_env[[".taxify_long_tip_shown"]])) {
      message("Tip: pipe into taxify_long() to reshape wide columns to long format.")
      .taxify_env[[".taxify_long_tip_shown"]] <- TRUE
    }

    # Initialize output columns with a typed NA sentinel from the source column,
    # so a zero-match group keeps the source type rather than collapsing to
    # logical.
    out_cols <- character(0L)
    for (g in groups) {
      for (base_col in names(value_cols)) {
        out_col <- .group_out_col(base_col, g, groups)
        out_cols <- c(out_cols, out_col)
        x <- set_col_value(x, out_col,
                           na_sentinel_for(grouped_df[[value_cols[[base_col]]]]))
      }
    }

    # The same fill the built-in grouped enrichments use.
    x <- .enrich_group_fill(x, grouped_df, lookup, groups, value_cols,
                            group_col)

    n_enriched <- sum(rowSums(!is.na(x[, out_cols, drop = FALSE])) > 0L)

    if (verbose) {
      n_x_valid <- sum(!is.na(x$accepted_id))
      message(sprintf(
        "add_data: %d of %d species matched (%0.1f%%). %d groups. %d names in data unmatched.",
        n_enriched, n_x_valid, 100 * n_enriched / max(n_x_valid, 1L),
        length(groups), n_data_unmatched
      ))
    }

    x <- register_user_data(x, data_label, n_enriched)

    # Stamp reshape metadata for taxify_long() auto-detection
    reshape_entry <- list(cols = names(value_cols), group_col = group_col)
    prev <- attr(x, "taxify_reshape") %||% list()
    attr(x, "taxify_reshape") <- c(prev, list(reshape_entry))

    return(x)
  }

  # ---- Check for conflicting duplicates ----
  trait_data <- data_joinable[, c(".add_data_key", ".add_data_name", cols),
                              drop = FALSE]
  report <- .add_data_dup_report(trait_data, cols)
  hint <- if (length(report$conflicting) > 0L) {
    .add_data_group_hint(data_joinable, species_col, cols)
  } else {
    ""
  }
  .add_data_report_dupes(list(report), hint = hint)
  trait_data <- trait_data[!duplicated(trait_data$`.add_data_key`), ,
                           drop = FALSE]

  # ---- Handle column name collisions ----
  existing_cols <- names(x)
  collision <- intersect(cols, existing_cols)
  col_rename <- stats::setNames(cols, cols)
  if (length(collision) > 0L) {
    if (verbose) {
      message(sprintf("Prefixing colliding column(s) with 'data_': %s",
                      paste(collision, collapse = ", ")))
    }
    for (cc in collision) {
      col_rename[cc] <- paste0("data_", cc)
    }
  }

  # ---- Left join ----
  # Vectorized match(): each output column starts as a typed NA sentinel from its
  # source column (a zero-match column keeps the source type, not logical), then
  # the matched rows are filled in one assignment.
  idx <- match(lookup, trait_data$`.add_data_key`)
  matched <- which(!is.na(idx))
  for (col in cols) {
    out_name <- col_rename[col]
    x <- set_col_value(x, out_name, na_sentinel_for(trait_data[[col]]))
    x[[out_name]][matched] <- trait_data[[col]][idx[matched]]
  }

  # ---- Summary ----
  n_joined <- length(matched)

  if (verbose) {
    n_x_valid <- sum(!is.na(x$accepted_id))
    message(sprintf(
      "add_data: %d of %d species matched (%0.1f%%). %d names in data unmatched.",
      n_joined, n_x_valid, 100 * n_joined / max(n_x_valid, 1L),
      n_data_unmatched
    ))
  }

  register_user_data(x, data_label, n_joined)
}


#' Record a table joined by add_data() in the result's metadata
#'
#' The table is kept under `taxify_meta$user_data`, apart from
#' `taxify_meta$enrichments`: [cite()] and [taxify_lock()] read the
#' enrichments as published datasets with a manifest entry, a citation and a
#' content id to reinstall, none of which a table of the user's own has.
#'
#' @param x The result being joined to.
#' @param label The table's name: the file name, or the expression passed as
#'   `data`.
#' @param n_matched Rows of `x` that received a value.
#' @return `x` with the table recorded.
#' @noRd
register_user_data <- function(x, label, n_matched) {
  meta <- attr(x, "taxify_meta")
  if (is.null(meta)) meta <- list()
  meta$user_data <- c(meta$user_data, list(list(
    name = label, n_matched = as.integer(n_matched)
  )))
  attr(x, "taxify_meta") <- meta
  x
}


#' A taxon join key that carries the backbone
#'
#' Backend ids are bare integers in most backbones -- GBIF `3244182`, ITIS
#' `1227121`, WCVP `4` -- and carry no namespace, so two rows matched by
#' different backbones can share one. Qualifying the id with the backbone that
#' issued it is what makes an id comparison mean "the same taxon" (#61).
#'
#' @param backbone,id Character vectors of the same length.
#' @return Character vector, `NA` wherever either side is missing.
#' @noRd
.taxon_key <- function(backbone, id) {
  if (is.null(backbone) || is.null(id)) return(rep(NA_character_, length(id)))
  key <- paste0(backbone, "\r", id)
  key[is.na(backbone) | is.na(id)] <- NA_character_
  key
}


#' The source key each row of a result joins to
#'
#' Two stages. The backbone-qualified id is exact, and is the only comparison
#' that is safe within one backbone. Rows it does not reach fall back to the
#' accepted name: `x` and `data` are matched independently, so a synonym in one
#' and the accepted name in the other can be resolved by different backbones,
#' which is exactly the case the roxygen promises resolves to the same key.
#'
#' @param x A `taxify()` result.
#' @param src The matched `data`, carrying `.add_data_key` / `.add_data_name`.
#' @return Character vector, one key (or `NA`) per row of `x`.
#' @noRd
.add_data_lookup <- function(x, src) {
  bb  <- if ("backbone" %in% names(x)) x$backbone else NULL
  idx <- match(.taxon_key(bb, x$accepted_id), src$`.add_data_key`)
  gap <- which(is.na(idx) & !is.na(x$accepted_name))
  if (length(gap) > 0L) {
    idx[gap] <- match(x$accepted_name[gap], src$`.add_data_name`)
  }
  src$`.add_data_key`[idx]
}


#' Rows of `data` that resolve to the same taxon: do they agree?
#'
#' Grouped by accepted name rather than by the backbone-qualified id, because
#' the same taxon reached through two backbones carries two ids and one name.
#' Reports rather than acts, so the flat and grouped joins can word one error
#' each while applying the same rule.
#'
#' @param df The matched rows, with `.add_data_name` and a key column.
#' @param cols The trait columns being joined.
#' @param key Character. The column holding the backbone-qualified key.
#' @return A list with `conflicting` (accepted names whose rows disagree) and
#'   `n_dup` (rows that duplicate a taxon already kept).
#' @noRd
.add_data_dup_report <- function(df, cols, key = ".add_data_key") {
  nm  <- df$`.add_data_name`
  dup <- unique(nm[duplicated(nm) & !is.na(nm)])
  conflicting <- character(0L)
  for (one in dup) {
    rows  <- df[!is.na(nm) & nm == one, cols, drop = FALSE]
    first <- rows[1L, , drop = FALSE]
    same  <- vapply(seq_len(nrow(rows))[-1L], function(i) {
      identical_row(first, rows[i, , drop = FALSE])
    }, logical(1L))
    if (!all(same)) conflicting <- c(conflicting, one)
  }
  list(conflicting = conflicting,
       n_dup = sum(duplicated(df[[key]])))
}


#' The `group_col` a conflicting flat join was probably missing
#'
#' A character/factor column with few distinct values relative to its length
#' (< 30% cardinality) and short entries (median <= 5 characters) looks like a
#' country or region code, i.e. grouped data joined flat.
#'
#' @param df The matched rows of `data`.
#' @param species_col,cols Columns that are not candidates.
#' @return A sentence to append to the error, or `""`.
#' @noRd
.add_data_group_hint <- function(df, species_col, cols) {
  candidates <- setdiff(names(df),
                        c(species_col, cols, ".add_data_key", ".add_data_name"))
  for (candidate in candidates) {
    vals <- df[[candidate]]
    if (!is.character(vals) && !is.factor(vals)) next
    vals <- vals[!is.na(vals)]
    if (length(vals) == 0L) next
    if (length(unique(vals)) / length(vals) < 0.3 &&
        stats::median(nchar(as.character(vals))) <= 5) {
      return(sprintf(
        paste0("\n  This looks like grouped data (multiple rows per species). ",
               "Try:\n    add_data(..., group_col = \"%s\")"),
        candidate))
    }
  }
  ""
}


#' Raise the duplicate verdict from one or more `.add_data_dup_report()`s
#'
#' Disagreement is an error, agreement a single warning, whether the join is
#' flat or grouped.
#'
#' @param reports List of reports (one per group, or one in total).
#' @param hint Character appended to the error (the `group_col` suggestion).
#' @param group_col Character or `NULL`; names the grouping in the error.
#' @return `NULL`, invisibly.
#' @noRd
.add_data_report_dupes <- function(reports, hint = "", group_col = NULL) {
  conflicting <- unique(unlist(lapply(reports, `[[`, "conflicting")))
  if (length(conflicting) > 0L) {
    where <- if (is.null(group_col)) "" else
      sprintf(" within one '%s' group", group_col)
    stop(sprintf(
      paste0("%d species in data resolved to the same accepted name%s but ",
             "have different trait values.\n  Examples: %s%s"),
      length(conflicting), where,
      paste(sprintf("'%s'", utils::head(conflicting, 3L)), collapse = ", "),
      hint), call. = FALSE)
  }
  n_dup <- sum(vapply(reports, `[[`, integer(1L), "n_dup"))
  if (n_dup > 0L) {
    warning(sprintf(
      "%d duplicate rows in data (same taxon, identical values) -- deduplicated.",
      n_dup), call. = FALSE)
  }
  invisible(NULL)
}


#' Compare two single-row data.frames for value equality
#'
#' Handles NA == NA as TRUE (both missing = same value).
#'
#' @param a Single-row data.frame.
#' @param b Single-row data.frame.
#' @return Logical scalar.
#' @noRd
identical_row <- function(a, b) {
  for (col in names(a)) {
    va <- a[[col]]
    vb <- b[[col]]
    if (is.na(va) && is.na(vb)) next
    if (is.na(va) || is.na(vb)) return(FALSE)
    if (va != vb) return(FALSE)
  }
  TRUE
}


#' Auto-detect the species name column in a data.frame
#'
#' Tests each character column by matching `head(10)` against the backbone.
#' Returns the column with the highest match rate.
#'
#' @param data A data.frame.
#' @param backbone Character vector of backbone names.
#' @param verbose Logical.
#' @return Column name (character scalar).
#' @noRd
detect_species_col <- function(data, backbone, verbose = TRUE) {
  char_cols <- names(data)[vapply(data, function(v) {
    is.character(v) || is.factor(v)
  }, logical(1L))]

  if (length(char_cols) == 0L) {
    stop("No character columns in data. Specify species_col explicitly.",
         call. = FALSE)
  }

  if (verbose) {
    message(sprintf("Auto-detecting species column among %d character columns...",
                    length(char_cols)))
  }

  n_probe <- min(10L, nrow(data))
  best_col <- NULL
  best_rate <- 0

  for (col in char_cols) {
    probe_names <- as.character(utils::head(data[[col]], n_probe))
    probe_names <- probe_names[!is.na(probe_names) & nzchar(probe_names)]
    if (length(probe_names) == 0L) next

    probe_result <- tryCatch(
      taxify_internal(probe_names, backbone = backbone, verbose = FALSE),
      error = function(e) NULL
    )
    if (is.null(probe_result)) next

    matched <- is_backbone_match(probe_result$match_type)
    match_rate <- sum(matched) / length(probe_names)
    if (verbose) {
      message(sprintf("  '%s': %d/%d matched (%0.0f%%)",
                      col, sum(matched),
                      length(probe_names), 100 * match_rate))
    }

    if (match_rate > best_rate) {
      best_rate <- match_rate
      best_col <- col
    }
  }

  if (is.null(best_col) || best_rate < 0.5) {
    stop(sprintf(
      paste0("Could not auto-detect species column (best match rate: %0.0f%%).\n",
             "  Specify species_col explicitly."),
      100 * best_rate
    ), call. = FALSE)
  }

  if (verbose) {
    message(sprintf("Detected species column: '%s' (%0.0f%% match rate)",
                    best_col, 100 * best_rate))
  }
  best_col
}


#' Auto-detect sheet and header row in an Excel file
#'
#' Scans sheets and candidate header rows to find the combination that
#' produces the best species-name match rate. Returns the best sheet,
#' start_row, and species_col.
#'
#' @param path Character. Path to the `.xlsx` file.
#' @param backbone Character vector of backbone names.
#' @param sheet Integer/character or NULL. If set, only that sheet is tested.
#' @param start_row Integer or NULL. If set, only that row is tested.
#' @param species_col Character or NULL. If set, only that column is probed.
#' @param verbose Logical.
#' @return A list with `sheet`, `start_row`, and `species_col`.
#' @noRd
detect_xlsx_layout <- function(path, backbone, sheet = NULL, start_row = NULL,
                               species_col = NULL, verbose = TRUE) {
  wb <- openxlsx2::wb_load(path)
  sheet_names <- wb$sheet_names

  sheets_to_try <- if (!is.null(sheet)) {
    sheet
  } else {
    seq_along(sheet_names)
  }

  rows_to_try <- if (!is.null(start_row)) {
    start_row
  } else {
    1L:20L
  }

  best <- list(sheet = 1L, start_row = 1L, species_col = NULL, rate = 0)

  if (verbose) message("Scanning Excel layout...")


  for (sh in sheets_to_try) {
    for (sr in rows_to_try) {
      df <- tryCatch(
        openxlsx2::read_xlsx(path, sheet = sh, start_row = sr),
        error = function(e) NULL
      )
      if (is.null(df) || nrow(df) < 2L || ncol(df) < 2L) next

      # Test candidate columns
      cols_to_try <- if (!is.null(species_col)) {
        if (species_col %in% names(df)) species_col else character(0L)
      } else {
        names(df)[vapply(df, is.character, logical(1L))]
      }
      if (length(cols_to_try) == 0L) next

      for (col in cols_to_try) {
        probe <- utils::head(df[[col]], 10L)
        probe <- probe[!is.na(probe) & nzchar(probe)]
        if (length(probe) < 2L) next

        result <- tryCatch(
          taxify_internal(probe, backbone = backbone, verbose = FALSE),
          error = function(e) NULL
        )
        if (is.null(result)) next

        rate <- sum(result$match_type != "none") / length(probe)
        if (rate > best$rate) {
          best <- list(sheet = sh, start_row = sr,
                       species_col = col, rate = rate)
          if (rate >= 0.8) break  # good enough, stop early
        }
      }
      if (best$rate >= 0.8) break
    }
    if (best$rate >= 0.8) break
  }

  if (best$rate < 0.1) {
    stop(paste0(
      "Could not find species names in any sheet/row of '", basename(path), "'.\n",
      "  Specify sheet, start_row, and species_col explicitly."
    ), call. = FALSE)
  }

  if (verbose) {
    sh_label <- if (is.numeric(best$sheet)) sheet_names[best$sheet] else best$sheet
    message(sprintf(
      "  Detected: sheet '%s', header row %d, species column '%s' (%0.0f%% match rate)",
      sh_label, best$start_row, best$species_col, 100 * best$rate
    ))
  }

  best
}
