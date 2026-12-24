# ---- S3 backend interface ----
#
# Each backend (WFO, COL, GBIF) implements these generics.
# Adding a new backend is O(1): define the methods, done.

#' Create a new taxify backend object
#'
#' @param name Character string identifying the backend.
#' @param ... Additional backend-specific fields.
#' @param class Character vector of subclasses.
#' @return A taxify_backend S3 object.
#' @noRd
new_backend <- function(name, ..., class = character()) {
  structure(list(name = name, ...), class = c(class, "taxify_backend"))
}


#' Build a backbone database from source
#'
#' Builds the backbone `.vtr` for a backend from its upstream Darwin Core source,
#' delegating to the sibling `taxifydb` package (which must be installed). This
#' is the from-source path, for rebuilding a backbone locally.
#'
#' Everyday use does not need this: [taxify()] auto-downloads the pre-built
#' `.vtr` on first use, and [taxify_download()] fetches a pre-built backbone
#' directly without `taxifydb`.
#'
#' @param backend A `taxify_backend` object or a character string
#'   (e.g., `"wfo"`).
#' @param dest Character. Destination directory. Defaults to
#'   [taxify_data_dir()].
#' @param verbose Logical. Print progress messages.
#' @param ... Additional arguments passed to methods.
#' @return The path to the `.vtr` file (invisibly).
#' @seealso [taxify_download()] to fetch a pre-built backbone, [taxify()]
#'   which downloads on first use.
#' @family Backbone data and cache
#' @examples
#' \dontrun{
#' taxify_build("wfo", dest = tempfile("taxify-build-"))
#' }
#'
#' @export
taxify_build <- function(backend, dest = NULL, verbose = TRUE, ...) {
  if (is.character(backend)) {
    backend <- resolve_backend(backend)
    return(taxify_build(backend, dest = dest, verbose = verbose, ...))
  }
  UseMethod("taxify_build")
}


#' Load a backbone into memory
#'
#' @param backend A taxify_backend object.
#' @param path Character. Path to the .vtr file. If NULL, uses the default
#'   location from [taxify_data_dir()].
#' @param ... Additional arguments passed to methods.
#' @return A vectra node (lazy handle to the backbone).
#' @noRd
taxify_load <- function(backend, path = NULL, ...) {
  UseMethod("taxify_load")
}


#' Exact matching against a backbone
#'
#' @param backend A taxify_backend object.
#' @param names_df A data.frame with columns `original` and `cleaned`.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param ... Additional arguments passed to methods.
#' @return A data.frame of matches.
#' @noRd
match_exact <- function(backend, names_df, vtr_path, ...) {
  UseMethod("match_exact")
}


#' Fuzzy matching against a backbone
#'
#' @param backend A taxify_backend object.
#' @param unmatched_df A data.frame of names that failed exact matching.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param method Character. Distance algorithm.
#' @param threshold Numeric. Maximum normalized distance.
#' @param names_df Data.frame from `clean_names()` with pre-cleaned names, one
#'   row per input.
#' @param ... Additional arguments passed to methods.
#' @return A data.frame of fuzzy matches.
#' @noRd
match_fuzzy <- function(backend, unmatched_df, vtr_path,
                        method = "dl", threshold = 0.2,
                        names_df, region = NULL,
                        range_mode = "present", ...) {
  UseMethod("match_fuzzy")
}


# ------------------------------------------------------------------
# Default S3 methods — shared across all backbones
# ------------------------------------------------------------------

#' @exportS3Method
taxify_load.taxify_backend <- function(backend, path = NULL, ...) {
  name <- backend$name
  path <- path %||% file.path(taxify_data_dir(), paste0(name, ".vtr"))
  if (!file.exists(path)) {
    stop(sprintf(
      "%s backbone not found at: %s\nRun taxify_download('%s') first.",
      toupper(name), path, name
    ), call. = FALSE)
  }
  path
}


#' @exportS3Method
match_exact.taxify_backend <- function(backend, names_df, vtr_path, ...) {
  n <- nrow(names_df)
  result <- empty_match_result(n, hierarchy = backend$col_map$hierarchy)
  result$input_name <- names_df$original
  result$is_hybrid  <- names_df$is_hybrid

  match_exact_compiled(result, names_df, vtr_path, backend$col_map,
                       normalize = code_spec(backend$code %||% "taxon")$normalize)
}


#' @exportS3Method
match_fuzzy.taxify_backend <- function(backend, unmatched_df, vtr_path,
                                       method = "dl", threshold = 0.2,
                                       names_df, region = NULL,
                                       range_mode = "present", ...) {
  result  <- unmatched_df
  col_map <- backend$col_map
  fuzzy_filter <- code_spec(backend$code %||% "taxon")$fuzzy_filter

  if (method == "jw" && threshold >= 1) {
    stop("fuzzy_threshold must be < 1 for fuzzy_method = 'jw' (Jaro-Winkler range is 0-1)")
  }

  result <- fuzzy_match_via_join(result, names_df, vtr_path, method, threshold,
                                 col_map, region = region,
                                 range_mode = range_mode,
                                 fuzzy_filter = fuzzy_filter)

  if (isTRUE(backend$prefix_fallback)) {
    result <- fuzzy_match_prefix_blocked(result, names_df, vtr_path, method,
                                         threshold, col_map, region = region,
                                         range_mode = range_mode,
                                         fuzzy_filter = fuzzy_filter)
  }

  result
}


# ------------------------------------------------------------------
# Shared compiled matching engine
# ------------------------------------------------------------------

#' Embed accepted taxon info at build time (synonym self-join)
#'
#' Used by the `taxifydb` build pipeline and by taxify's own test fixtures.
#' For every synonym row, resolves the accepted taxon and embeds its name,
#' family, genus, and (when `authorship_col` is supplied) authorship directly.
#' Handles synonym chains by iterating until stable (max 10 hops).
#'
#' @param df The full backbone data.frame.
#' @param id_col Name of the taxon ID column.
#' @param acc_id_col Name of the accepted name usage ID column.
#' @param name_col Name of the canonical name column.
#' @param family_col Name of the family column, or `NULL` for a backbone
#'   without one (a syntaxon backbone); `accepted_family` is then not added.
#' @param genus_col Name of the genus column, or `NULL` likewise.
#' @param status_col Name of the taxonomic status column.
#' @param synonym_pattern Regex pattern to detect synonyms in status column.
#' @param authorship_col Optional name of the authorship column. When supplied,
#'   the resolved accepted name's authorship is embedded as
#'   `accepted_authorship` (so a synonym row carries the accepted taxon's
#'   author, not its own). When `NULL`, `accepted_authorship` is filled with
#'   `NA`.
#' @return The data.frame with added columns: accepted_name, accepted_family,
#'   accepted_genus, accepted_taxon_id, accepted_authorship, is_synonym.
#' @keywords internal
#' @family Low-level building blocks
#' @examples
#' df <- data.frame(id = c("1", "2"), accepted = c("1", "1"),
#'                  name = c("Picea abies", "Pinus abies"),
#'                  status = c("ACCEPTED", "SYNONYM"))
#' embed_accepted(df, "id", "accepted", "name", status_col = "status")
#'
#' @export
embed_accepted <- function(df, id_col, acc_id_col, name_col, family_col = NULL,
                           genus_col = NULL, status_col,
                           synonym_pattern = "SYNONYM",
                           authorship_col = NULL) {
  n <- nrow(df)

  # Detect synonyms
  is_syn <- !is.na(df[[status_col]]) &
    grepl(synonym_pattern, df[[status_col]])

  # Default: accepted = self

  have_auth <- !is.null(authorship_col) && authorship_col %in% names(df)

  # Each embedded accepted_* column and the source column it copies from the
  # accepted row. A backbone without a family or genus (a syntaxon backbone)
  # carries no accepted_family / accepted_genus.
  carry <- c(accepted_name = name_col, accepted_family = family_col,
             accepted_genus = genus_col, accepted_taxon_id = id_col,
             accepted_authorship = if (have_auth) authorship_col)
  copy_from <- function(df, rows, from) {
    for (k in names(carry)) df[[k]][rows] <- df[[carry[[k]]]][from]
    df
  }

  for (k in names(carry)) df[[k]] <- df[[carry[[k]]]]
  if (!have_auth) df$accepted_authorship <- NA_character_
  df$is_synonym <- FALSE

  # Build ID → row index lookup
  id_to_row <- match(df[[acc_id_col]], df[[id_col]])

  # One-hop resolution
  resolved <- is_syn & !is.na(id_to_row)
  if (any(resolved)) {
    df <- copy_from(df, resolved, id_to_row[resolved])
    df$is_synonym[resolved] <- TRUE
  }

  # Unresolvable synonyms (accepted ID not found): keep as synonym, self-ref
  unresolved_syn <- is_syn & !resolved
  df$is_synonym[unresolved_syn] <- TRUE

  # Chase synonym chains: if accepted target is itself a synonym, follow
  for (iter in seq_len(10L)) {
    # Find rows where our accepted target is also a synonym
    acc_rows <- match(df$accepted_taxon_id, df[[id_col]])
    chain <- df$is_synonym &
      !is.na(acc_rows) &
      df$is_synonym[acc_rows] &  # target is also a synonym
      df$accepted_taxon_id != df[[id_col]]  # not self-referencing

    # Remove NAs
    chain[is.na(chain)] <- FALSE
    if (!any(chain)) break

    # Follow one more hop via the target's accepted_taxon_id
    chain_target <- acc_rows[chain]
    next_acc_id <- df$accepted_taxon_id[chain_target]
    next_row <- match(next_acc_id, df[[id_col]])
    has_next <- !is.na(next_row)

    if (!any(has_next)) break
    chain_idx <- which(chain)[has_next]
    next_row <- next_row[has_next]

    df <- copy_from(df, chain_idx, next_row)
  }

  df
}


#' Precompute matching keys at build time
#'
#' Used by the `taxifydb` build pipeline and by taxify's own test fixtures.
#' Adds `key_ci`, `key_normalized`, `key_species`, and `fuzzy_block` columns
#' to the backbone data.frame for direct lookup at query time. For a syntaxon
#' backbone (`code = "syntaxon"`) it adds `key_ci`, `key_normalized` (from
#' [normalize_syntaxon_name()]), `block_key`, the name's first word, which
#' the fuzzy pass groups candidates by, and `key_stem`, the name's plant-name
#' stems without their epithets, which resolves a unit written in short form;
#' a syntaxon has no genus or epithet.
#'
#' @param df The backbone data.frame.
#' @param name_col Name of the canonical name column.
#' @param genus_col Name of the genus column (taxon code only).
#' @param epithet_col Name of the specific epithet column (taxon code only).
#' @param code Nomenclature code of the backbone: `"taxon"` (default) or
#'   `"syntaxon"`.
#' @return The data.frame with added key columns.
#' @keywords internal
#' @family Low-level building blocks
#' @examples
#' df <- data.frame(name = "Pinus sylvestris", genus = "Pinus",
#'                  epithet = "sylvestris")
#' precompute_keys(df, "name", "genus", "epithet")
#'
#' @export
precompute_keys <- function(df, name_col, genus_col = NULL, epithet_col = NULL,
                            code = "taxon") {
  df$key_ci <- tolower(df[[name_col]])
  df$key_normalized <- code_spec(code)$normalize(df[[name_col]])
  if (code != "taxon") {
    df$block_key <- sub(" .*$", "", df[[name_col]])
    df$key_stem  <- syntaxon_stem_key(df[[name_col]])
    return(df)
  }

  # key_species: "Genus epithet" for infraspecific names (3+ words)
  # Allows fallback from "Genus epithet var. foo" to "Genus epithet"
  has_genus <- !is.na(df[[genus_col]]) & nzchar(df[[genus_col]])
  has_epithet <- !is.na(df[[epithet_col]]) & nzchar(df[[epithet_col]])
  df$key_species <- ifelse(
    has_genus & has_epithet,
    paste(df[[genus_col]], df[[epithet_col]]),
    NA_character_
  )

  # Compound fuzzy blocking key: genus + first 2 chars of epithet (lowered).
  # Splits large genera (Hieracium: 31k → ~1k per sub-block) for faster
  # fuzzy_join while preserving full quality via genus-only fallback.
  ep_prefix <- ifelse(has_epithet,
                       tolower(substr(df[[epithet_col]], 1L, 2L)), "")
  df$fuzzy_block <- paste0(tolower(df[[genus_col]]), ":", ep_prefix)

  df
}


#' Shared exact matching against a compiled backbone
#'
#' All backbones delegate to this function. Uses inner_join with temp .vtr
#' query tables for index-accelerated matching. Accepted info is read
#' directly from precomputed columns.
#'
#' @param result The match result data.frame (from `empty_match_result()`).
#' @param names_df The cleaned names data.frame from `clean_names()`.
#' @param vtr_path Path to the compiled backbone .vtr.
#' @param col_map Named list mapping logical roles to column names.
#' @param normalize The nomenclature code's normalization key function (the
#'   one the backbone's `key_normalized` was built with).
#' @return The updated result data.frame.
#' @noRd
match_exact_compiled <- function(result, names_df, vtr_path, col_map,
                                 normalize = normalize_epithets) {
  cleaned     <- names_df$cleaned
  genus_only  <- names_df$genus_only
  has_name    <- !is.na(cleaned)
  hybrid_name <- names_df$hybrid_name
  hybrid_type <- names_df$hybrid_type %||% rep(NA_character_, nrow(names_df))
  n <- nrow(names_df)

  # Nothing to match only when there is neither a cleaned name nor a hybrid
  # backbone-form key (a formula carries the latter but no cleaned name).
  if (!any(has_name) && all(is.na(hybrid_name))) return(result)

  name_col  <- col_map$name
  genus_col <- col_map$genus

  blk <- backbone_block(vtr_path)

  # Helper: block_lookup → attach row_idx and feed to fill_compiled_matches
  lookup_and_fill <- function(result, keys, row_indices, column, match_type,
                              ci = FALSE) {
    hits <- vectra::block_lookup(blk, column, keys, ci = ci)
    if (nrow(hits) == 0L) return(result)
    # Map query_idx (1-based into keys) to original row_idx
    hits$row_idx <- row_indices[hits$query_idx]
    hits$query_idx <- NULL
    fill_compiled_matches(result, hits, match_type, col_map)
  }

  # --- Pass A: Aggregate taxon (preserve mode) ---
  # For aggregate-concept inputs, match the dedicated aggregate taxon
  # ("<binomial> aggr.") before falling back to the binomial species. agg_key is
  # populated only in preserve mode; NA (or absent) otherwise, so this pass is a
  # no-op under aggregates = "collapse".
  agg_key <- names_df$agg_key
  if (!is.null(agg_key)) {
    agg_mask <- has_name & !is.na(agg_key) & is.na(result$match_type)
    if (any(agg_mask)) {
      result <- lookup_and_fill(result, agg_key[agg_mask], which(agg_mask),
                                name_col, "exact")
    }
  }

  # --- Pass 0: Genus-only ---
  genus_mask <- has_name & genus_only & is.na(result$match_type)
  if (any(genus_mask)) {
    result <- lookup_and_fill(result, cleaned[genus_mask], which(genus_mask),
                              name_col, "exact")
  }

  # --- Pass 1: Hybrid backbone form (multiplication sign retained) ---
  # Backbones keep the sign: nothospecies "Genus [x] epithet", nothogenus
  # "[x] Genus ..." (where [x] is U+00D7). For a nothogenus, also try the
  # no-space "[x]Genus ..." spelling some backbones store.
  hybrid_mask <- has_name & !genus_only & !is.na(hybrid_name) &
    is.na(result$match_type)
  if (any(hybrid_mask)) {
    hk_idx <- which(hybrid_mask)
    keys <- hybrid_name[hk_idx]
    ridx <- hk_idx
    ng <- !is.na(hybrid_type[hk_idx]) & hybrid_type[hk_idx] == "nothogenus"
    if (any(ng)) {
      keys <- c(keys, sub(" ", "", keys[ng], fixed = TRUE))
      ridx <- c(ridx, hk_idx[ng])
    }
    result <- lookup_and_fill(result, keys, ridx, name_col, "exact")
  }

  # --- Pass 1b: Full hybrid-formula string ---
  # A formula ("Salix alba × Salix fragilis") has no cleaned name (has_name is
  # FALSE), so it is skipped by the passes above. Try the full parent-expanded
  # formula first: some backbones store it as a name/synonym of the resulting
  # nothospecies, in which case the cross resolves normally. When it misses the
  # row stays unmatched and is finalized as "hybrid_formula" (parents then feed
  # the trait fallback).
  is_formula <- !is.na(hybrid_type) & hybrid_type == "formula" &
    !is.na(hybrid_name)
  fmask <- is_formula & is.na(result$match_type)
  if (any(fmask)) {
    result <- lookup_and_fill(result, hybrid_name[which(fmask)], which(fmask),
                              name_col, "exact")
    ci_still <- is_formula & is.na(result$match_type)
    if (any(ci_still)) {
      result <- lookup_and_fill(result, tolower(hybrid_name[which(ci_still)]),
                                which(ci_still), "key_ci", "exact_ci")
    }
    norm_still <- is_formula & is.na(result$match_type)
    if (any(norm_still)) {
      result <- lookup_and_fill(result,
                                normalize(hybrid_name[which(norm_still)]),
                                which(norm_still), "key_normalized", "exact_ci")
    }
  }

  # --- Passes 2-4, over each rendering of the name ---
  # The cleaned name first; for an infraspecific name then its rank written
  # with and without the notho- prefix, then the marker-less trinomial
  # (infra_key_variants()). Each
  # rendering runs the full exact -> case-insensitive -> normalized ladder
  # before the next is tried, so a backbone holding the name as written is
  # never pre-empted by a looser rendering. The species a trinomial belongs to
  # is not tried here: match_rank_fallback() settles that after fuzzy matching.
  variants <- infra_key_variants(cleaned)
  renderings <- list(cleaned, variants$folded, variants$notho, variants$bare)
  for (v in seq_along(renderings)) {
    key <- renderings[[v]]
    has_key <- !is.na(key)

    # Pass 2: Exact (case-sensitive)
    exact_mask <- has_key & !genus_only & is.na(result$match_type)
    if (any(exact_mask)) {
      result <- lookup_and_fill(result, key[exact_mask], which(exact_mask),
                                name_col, "exact")
    }

    # Pass 3: Case-insensitive
    ci_mask <- has_key & !genus_only & is.na(result$match_type)
    if (any(ci_mask)) {
      result <- lookup_and_fill(result, tolower(key[ci_mask]), which(ci_mask),
                                "key_ci", "exact_ci")
    }

    # Pass 4: Latin orthographic normalization (the hybrid backbone form rides
    # with the cleaned name)
    norm_mask <- has_key & is.na(result$match_type)
    if (any(norm_mask)) {
      norm_idx <- which(norm_mask)
      nk_keys  <- normalize(key[norm_mask])
      nk_ridx  <- norm_idx
      if (v == 1L) {
        norm_hybrid <- ifelse(!is.na(hybrid_name[norm_mask]),
                              normalize(hybrid_name[norm_mask]),
                              NA_character_)
        has_hyb <- !is.na(norm_hybrid)
        nk_ridx <- c(nk_ridx, norm_idx[has_hyb])
        nk_keys <- c(nk_keys, norm_hybrid[has_hyb])
      }
      valid_nk <- !is.na(nk_keys)
      if (any(valid_nk)) {
        result <- lookup_and_fill(result, nk_keys[valid_nk], nk_ridx[valid_nk],
                                  "key_normalized", "exact_ci")
      }
    }
  }

  result
}


#' Backbone records that differ from an infraspecific name only in its rank
#'
#' Looks up every ranked rendering of the names (`infra_rank_renderings()`) and
#' keeps, per name, the records closest in spelling: as written, then ignoring
#' case, then under Latin orthography. A name whose epithets the backbone
#' files at two ranks under different accepted taxa ("Aus bus subsp. cus" and
#' "Aus bus var. cus") names neither of them, so it is reported as ambiguous
#' instead.
#'
#' @param cleaned Character vector of cleaned names.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param col_map Named list mapping logical roles to column names.
#' @return A list: `hits`, the backbone rows with `query`, the position in
#'   `cleaned`, and `spelled`, whether the epithets are spelled as in the
#'   record; `ambiguous`, the positions with records of different taxa.
#' @noRd
rank_variant_records <- function(cleaned, vtr_path, col_map) {
  none <- list(hits = NULL, ambiguous = integer(0L))
  r <- infra_rank_renderings(cleaned)
  if (nrow(r) == 0L) return(none)
  hits <- vectra::block_lookup(backbone_block(vtr_path), "key_normalized",
                               normalize_epithets(r$name))
  if (nrow(hits) == 0L) return(none)

  asked <- r$name[hits$query_idx]
  found <- hits[[col_map$name]]
  tier  <- ifelse(found == asked, 1L,
                  ifelse(tolower(found) == tolower(asked), 2L, 3L))
  hits$query     <- r$idx[hits$query_idx]
  hits$query_idx <- NULL
  hits$spelled   <- tier == 1L
  hits <- hits[tier == stats::ave(tier, hits$query, FUN = min), , drop = FALSE]

  n_distinct <- function(v) tapply(v, hits$query, function(e) length(unique(e)))
  several <- n_distinct(hits[[col_map$name]]) > 1L &
    n_distinct(hits$accepted_taxon_id) > 1L
  ambiguous <- as.integer(names(several)[several])
  list(hits = hits[!hits$query %in% ambiguous, , drop = FALSE],
       ambiguous = ambiguous)
}


#' Match a trinomial written without its rank marker
#'
#' "Pinus nigra laricio" is the name a botanical backbone holds as "Pinus nigra
#' subsp. laricio": the rank is missing from the input, not different. The
#' counterpart of the marker-less rendering `match_exact_compiled()` tries for a
#' name written with its rank. Runs before fuzzy matching, which would compare
#' the marker letter by letter.
#'
#' @inheritParams match_rank_fallback
#' @return The updated result data.frame.
#' @noRd
match_unranked_trinomial <- function(backend, result, names_df, vtr_path) {
  rows <- which(is.na(result$match_type) & !is.na(names_df$cleaned) &
                  is.na(names_df$infra_rank) & !names_df$genus_only)
  if (length(rows) == 0L) return(result)
  hits <- rank_variant_records(names_df$cleaned[rows], vtr_path,
                               backend$col_map)$hits
  if (is.null(hits) || nrow(hits) == 0L) return(result)
  hits$row_idx <- rows[hits$query]
  for (spelled in c(TRUE, FALSE)) {
    part <- hits[hits$spelled == spelled, , drop = FALSE]
    if (nrow(part) == 0L) next
    result <- fill_compiled_matches(result, part,
                                    if (spelled) "exact" else "exact_ci",
                                    backend$col_map)
  }
  result
}


#' Keep the fuzzy candidates that share an infraspecific name's epithets
#'
#' String distance counts the letters of the rank marker, so "Pinus nigra var.
#' laricio" is closer to "Pinus nigra var. maritima" than to "Pinus nigra
#' subsp. laricio". Where the backbone holds the same epithets at another rank,
#' only that record is a candidate; where it holds them for more than one taxon,
#' none is, and the name is left to the species fallback.
#'
#' @param matches Collected `fuzzy_join()` output with `row_idx`.
#' @param names_df Data.frame from `clean_names()`.
#' @param name_col Name column of the backbone.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @return `matches`, row-filtered.
#' @noRd
filter_fuzzy_rank_variants <- function(matches, names_df, name_col, vtr_path) {
  if (nrow(matches) == 0L) return(matches)
  rows <- unique(matches$row_idx)
  same <- rank_variant_records(names_df$cleaned[rows], vtr_path,
                               .backbone_col_map)
  settled <- rows[unique(c(same$hits$query, same$ambiguous))]
  pair <- function(row, name) paste(row, name, sep = "\r")
  keep <- !matches$row_idx %in% settled |
    pair(matches$row_idx, matches[[name_col]]) %in%
      pair(rows[same$hits$query], same$hits[[name_col]])
  matches[keep, , drop = FALSE]
}


#' Resolve an absent infraspecific name to its species
#'
#' The last matching stage, after exact and fuzzy matching have both failed on
#' the full name: a trinomial the backbone does not carry ("Quercus robur var.
#' xyz") resolves to the species it belongs to, labelled `"rank_fallback"` so
#' the result says the rank was not reached. Running it last is what keeps an
#' accepted subspecies from being answered by its parent, and a misspelled
#' infraspecific epithet from skipping the fuzzy stage that would correct it.
#'
#' @param backend A taxify_backend object (supplies `col_map`).
#' @param result The match result data.frame.
#' @param names_df Data.frame from `clean_names()`.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @return The updated result data.frame.
#' @noRd
match_rank_fallback <- function(backend, result, names_df, vtr_path) {
  cleaned <- names_df$cleaned
  n_tok <- lengths(strsplit(ifelse(is.na(cleaned), "", cleaned), " ",
                            fixed = TRUE))
  rows <- which(is.na(result$match_type) & !is.na(result$input_name) &
                  !is.na(cleaned) & n_tok >= 3L & !names_df$genus_only)
  if (length(rows) == 0L) return(result)

  col_map <- backend$col_map
  blk <- backbone_block(vtr_path)

  species <- sub("^(\\S+\\s+\\S+)\\s+.*$", "\\1", cleaned[rows])
  ladder <- list(
    list(col = col_map$name,     key = function(s) s),
    list(col = "key_ci",         key = tolower),
    list(col = "key_normalized", key = normalize_epithets)
  )
  for (step in ladder) {
    todo <- is.na(result$match_type[rows])
    if (!any(todo)) break
    hits <- vectra::block_lookup(blk, step$col, step$key(species[todo]))
    if (nrow(hits) == 0L) next
    hits$row_idx <- rows[todo][hits$query_idx]
    hits$query_idx <- NULL
    result <- fill_compiled_matches(result, hits, "rank_fallback", col_map)
  }
  result
}


#' Standardize backbone columns for pick_best_vec
#'
#' Maps backend-specific column names (via `col_map`) onto the generic column
#' names `pick_best_vec()` / `score_candidates()` expect: `taxonID`,
#' `taxonRank`, `taxonomicStatus`, and `matched_name_std` (the matched
#' backbone name, used for the epithet-preservation tiebreak).
#'
#' @param matches Collected query output.
#' @param col_map Named list mapping logical roles to column names.
#' @return `matches` with the standardized columns added.
#' @noRd
standardize_pick_cols <- function(matches, col_map) {
  matches$taxonID         <- matches[[col_map$id]]
  matches$taxonRank       <- matches[[col_map$rank]]
  matches$taxonomicStatus <- matches[[col_map$status]]
  matches$matched_name_std <-
    if (!is.null(col_map$name) && col_map$name %in% names(matches)) {
      matches[[col_map$name]]
    } else {
      NA_character_
    }
  matches
}


#' Fill match results from compiled backbone (vectorized)
#'
#' Reads accepted info directly from precomputed backbone columns.
#' No synonym resolution pass needed.
#'
#' @param result Match result data.frame (modified in parent frame).
#' @param matches Collected query output with row_idx column.
#' @param match_type "exact" or "exact_ci".
#' @param col_map Named list mapping logical roles to column names.
#' @param name_col_override If set, use this column for matched_name instead
#'   of col_map$name.
#' @noRd
fill_compiled_matches <- function(result, matches, match_type, col_map) {
  matches <- standardize_pick_cols(matches, col_map)

  best <- pick_best_vec(matches)
  idx <- best$row_idx

  # Only fill rows not already matched
  new_match <- is.na(result$match_type[idx])
  if (!any(new_match)) return(result)
  idx <- idx[new_match]
  best <- best[new_match, , drop = FALSE]

  result <- write_match_rows(result, idx, best, col_map)
  result$match_type[idx] <- match_type
  result$fuzzy_dist[idx] <- NA_real_
  result
}


#' Write the matched backbone records into result rows
#'
#' The one place a picked backbone row becomes result columns, shared by every
#' matching pass: the matched record's own name, ID, rank, authorship and
#' status, the accepted taxon it resolves to (with that taxon's family and
#' genus, or for a syntaxon backbone its ancestors in `col_map$hierarchy`),
#' and every accepted ID among the candidates. `match_type` and `fuzzy_dist` describe how
#' the row was reached and are left to the caller.
#'
#' @param result Match result data.frame.
#' @param idx Integer result rows to write.
#' @param best Backbone rows (unified schema plus the embedded `accepted_*`
#'   columns), aligned with `idx`.
#' @param col_map Named list mapping logical roles to column names.
#' @return `result` with those rows written.
#' @noRd
write_match_rows <- function(result, idx, best, col_map) {
  col_or_na <- function(col) {
    if (!is.null(col) && col %in% names(best)) best[[col]]
    else rep(NA_character_, nrow(best))
  }
  result$matched_name[idx]        <- best[[col_map$name]]
  result$taxon_id[idx]            <- best[[col_map$id]]
  result$rank[idx]                <- tolower(best[[col_map$rank]])
  result$family[idx]              <- col_or_na("accepted_family")
  result$genus[idx]               <- col_or_na("accepted_genus")
  for (h in col_map$hierarchy) result[[h]][idx] <- col_or_na(h)
  result$epithet[idx]             <- col_or_na(col_map$epithet)
  result$authorship[idx]          <- col_or_na(col_map$authorship)
  result$accepted_authorship[idx] <- col_or_na("accepted_authorship")
  result$accepted_name[idx]       <- best$accepted_name
  result$accepted_id[idx]         <- best$accepted_taxon_id
  result$is_synonym[idx]          <- best$is_synonym
  result$taxonomic_status[idx]    <- col_or_na(col_map$status)
  result$n_ids[idx]               <- best$n_ids %||% NA_integer_
  result$accepted_ids[idx]        <- best$accepted_ids %||% NA_character_
  result$pick_basis[idx]          <- best$pick_basis %||% NA_character_
  result
}


#' The materialized backbone block, loaded once per build per session
#'
#' @param vtr_path Path to the backbone `.vtr`.
#' @return A `vectra_block`.
#' @noRd
backbone_block <- function(vtr_path) {
  blk <- loaded_backbone_block(vtr_path)
  if (is.null(blk)) {
    blk <- vectra::materialize(vectra::tbl(vtr_path))
    .taxify_env[[backbone_memo_key(".blk_", vtr_path)]] <- blk
  }
  blk
}

#' The materialized backbone block if this session has already loaded it
#'
#' @param vtr_path Path to the backbone `.vtr`.
#' @return A `vectra_block`, or `NULL` when the build is not loaded.
#' @noRd
loaded_backbone_block <- function(vtr_path) {
  .taxify_env[[backbone_memo_key(".blk_", vtr_path)]]
}


# ------------------------------------------------------------------
# Shared fuzzy matching via vectra::fuzzy_join()
# ------------------------------------------------------------------

#' Whether a fuzzy_threshold requests integer (raw edit count) mode
#' @noRd
is_integer_fuzzy_threshold <- function(threshold) threshold >= 1

#' Normalized max_dist to pass to vectra::fuzzy_join()
#'
#' vectra's `fuzzy_join()` only accepts a normalized distance in (0, 1].
#' Integer (raw edit count) mode -- documented on `taxify()`'s
#' `fuzzy_threshold` but not something the C engine implements -- is built on
#' top of it here: the join runs at the loosest normalized bound (1, every
#' genus-blocked candidate), and `filter_by_raw_edits()` below turns the
#' reported normalized `fuzzy_dist` back into a raw edit count for filtering.
#' @noRd
vectra_max_dist <- function(threshold) {
  if (is_integer_fuzzy_threshold(threshold)) 1 else threshold
}

#' Filter fuzzy_join() matches by raw edit count in integer mode
#'
#' `fuzzy_dist` is exactly `raw_edits / max(len_a, len_b)` (see vectra's
#' `compute_dist()`), so multiplying back by the longer of the two matched
#' strings recovers the raw edit count exactly.
#'
#' @param matches Collected `fuzzy_join()` output with a `fuzzy_dist` column.
#' @param threshold The `fuzzy_threshold` value passed to `taxify()`.
#' @param probe_col,build_col Names of the matched name columns on the probe
#'   and build side.
#' @return `matches`, unchanged in fractional mode; row-filtered in integer
#'   mode.
#' @noRd
filter_by_raw_edits <- function(matches, threshold, probe_col, build_col) {
  if (nrow(matches) == 0L || !is_integer_fuzzy_threshold(threshold)) {
    return(matches)
  }
  max_len <- pmax(nchar(matches[[probe_col]]), nchar(matches[[build_col]]))
  raw_edits <- round(matches$fuzzy_dist * max_len)
  matches[raw_edits <= threshold, , drop = FALSE]
}


#' Run fuzzy matching using vectra's C-level fuzzy_join with OpenMP
#'
#' Shared implementation for all backbones. Builds a query .vtr from unmatched
#' rows, runs a genus-blocked fuzzy_join against the backbone, picks the best
#' match per input name, and fills the result data.frame.
#'
#' @param result The match result data.frame (from match_exact).
#' @param names_df Data.frame from `clean_names()`, one row per input.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param method Character. Distance algorithm.
#' @param threshold Numeric. Maximum normalized distance.
#' @param col_map Named list mapping logical roles to backbone column names.
#' @return The updated result data.frame.
#' @noRd
fuzzy_match_via_join <- function(result, names_df, vtr_path, method, threshold,
                                 col_map, region = NULL,
                                 range_mode = "present", fuzzy_filter = NULL) {
  unmatched_rows <- which(is.na(result$match_type) & !is.na(result$input_name))
  if (length(unmatched_rows) == 0L) return(result)

  # Cleaned names and genera for unmatched rows
  cleaned_names <- names_df$cleaned[unmatched_rows]
  cleaned_names <- ifelse(!is.na(cleaned_names) & nzchar(cleaned_names),
                          cleaned_names, NA_character_)

  genera <- ifelse(!is.na(cleaned_names), sub(" .*", "", cleaned_names),
                   NA_character_)

  valid <- !is.na(cleaned_names)
  if (!any(valid)) return(result)

  query_df <- data.frame(
    row_idx = unmatched_rows[valid],
    cleaned_name = cleaned_names[valid],
    query_genus = genera[valid],
    stringsAsFactors = FALSE
  )

  # --- Pre-filter backbone via block_lookup ---
  # Instead of fuzzy_join against the full backbone (6.4M rows, slow
  # materialization), use the already-materialized block to extract only
  # candidate rows for the relevant genera. This reduces the fuzzy_join
  # right side from millions of rows to thousands.
  blk <- backbone_block(vtr_path)

  unique_genera <- unique(query_df$query_genus)
  unique_genera <- unique_genera[!is.na(unique_genera)]
  candidates <- vectra::block_lookup(blk, col_map$genus, unique_genera,
                                     ci = TRUE)
  if (nrow(candidates) == 0L) return(result)

  # Write small candidate set to temp .vtr for fuzzy_join
  tmp_candidates <- tempfile(fileext = ".vtr")
  tmp_query <- tempfile(fileext = ".vtr")
  on.exit(unlink(c(tmp_candidates, tmp_query)), add = TRUE)
  vectra::write_vtr(candidates, tmp_candidates)
  vectra::write_vtr(query_df, tmp_query)

  by_vec <- stats::setNames(col_map$name, "cleaned_name")
  block_vec <- stats::setNames(col_map$genus, "query_genus")

  # A fuzzy_join that finds no candidate within `threshold` returns 0 rows
  # normally (no error), which is a legitimate "no fuzzy match" outcome. Only a
  # genuine engine error (bad threshold type, missing column, OOM) reaches the
  # handler, so surface it as a warning rather than silently degrading to an
  # empty result.
  matches <- tryCatch(
    vectra::fuzzy_join(
      vectra::tbl(tmp_query),
      vectra::tbl(tmp_candidates),
      by = by_vec,
      method = method,
      max_dist = vectra_max_dist(threshold),
      block_by = block_vec,
      n_threads = 4L
    ) |> vectra::collect(),
    error = function(e) {
      warning(sprintf("fuzzy matching failed: %s", conditionMessage(e)),
              call. = FALSE)
      data.frame()
    }
  )

  matches <- filter_by_raw_edits(matches, threshold, "cleaned_name", col_map$name)
  if (!is.null(fuzzy_filter)) {
    matches <- fuzzy_filter(matches, names_df, col_map$name, vtr_path)
  }

  if (nrow(matches) > 0L) {
    matches <- standardize_pick_cols(matches, col_map)
    matches <- filter_fuzzy_by_region(matches, region, range_mode)
  }

  if (nrow(matches) > 0L) {
    best <- pick_best_vec(matches)
    idx <- best$row_idx
    result <- write_match_rows(result, idx, best, col_map)
    result$match_type[idx] <- "fuzzy"
    result$fuzzy_dist[idx] <- best$fuzzy_dist
  }

  result
}


#' Get or create a compact backbone .vtr for fuzzy matching
#'
#' Selects only the columns needed for matching (no extra WFO/COL columns),
#' writes to a temp .vtr once per session. Sorted by genus for zone-map
#' pruning. Much smaller than the full backbone -> faster fuzzy_join I/O.
#'
#' @param vtr_path Path to the full backbone .vtr.
#' @param col_map Named list mapping logical roles to column names.
#' @return Path to the compact .vtr (cached per session).
#' @noRd
get_fuzzy_bb <- function(vtr_path, col_map) {
  cache_key <- backbone_memo_key(".fuzzy_bb_", vtr_path)
  cached <- .taxify_env[[cache_key]]
  if (!is.null(cached) && file.exists(cached)) return(cached)

  # Select only columns needed for matching + accepted info.
  # fuzzy_block is precomputed at build time by precompute_keys().
  keep_cols <- unique(c(
    col_map$name, col_map$genus, col_map$id, col_map$rank,
    col_map$status, col_map$epithet, col_map$authorship, col_map$hierarchy,
    "accepted_name", "accepted_family", "accepted_genus",
    "accepted_taxon_id", "accepted_authorship", "is_synonym", "fuzzy_block",
    "n_occurrences", "year", "bracket_authorship",
    "name_published_in", "kingdom"
  ))

  # Drop any columns a pre-accepted_authorship backbone .vtr does not carry,
  # so selection stays valid against older downloads.
  available <- vtr_schema(vtr_path)
  keep_cols <- intersect(keep_cols, available)

  fuzzy_path <- tempfile(fileext = ".vtr")
  vectra::tbl(vtr_path) |>
    vectra::select(!!!lapply(keep_cols, as.name)) |>
    vectra::write_vtr(fuzzy_path, batch_size = 50000L)

  .taxify_env[[cache_key]] <- fuzzy_path
  fuzzy_path
}


#' Prefix-blocked fuzzy fallback for misspelled genera
#'
#' After genus-blocked fuzzy matching, names with a misspelled genus remain
#' unmatched, because the genus block never pulled their candidates. This pass
#' re-blocks on the first 2 characters of the name instead of the genus, so a
#' genus typo that preserves those 2 characters can still match. Typos in the
#' first 2 characters are not caught. The query side is the full backbone (via
#' `get_fuzzy_bb`), kept tractable by the prefix block.
#'
#' @param result The match result data.frame.
#' @param names_df Data.frame from `clean_names()`.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param method Character. Distance algorithm.
#' @param threshold Numeric. Maximum normalized distance.
#' @param col_map Named list mapping logical roles to backbone column names.
#' @return The updated result data.frame.
#' @noRd
fuzzy_match_prefix_blocked <- function(result, names_df, vtr_path, method,
                                       threshold, col_map, region = NULL,
                                       range_mode = "present",
                                       fuzzy_filter = NULL) {
  unmatched_rows <- which(is.na(result$match_type) & !is.na(result$input_name))
  if (length(unmatched_rows) == 0L) return(result)

  cleaned_names <- names_df$cleaned[unmatched_rows]
  cleaned_names <- ifelse(!is.na(cleaned_names) & nzchar(cleaned_names),
                          cleaned_names, NA_character_)

  valid <- !is.na(cleaned_names)
  if (!any(valid)) return(result)

  # Use 2-char prefix blocking to reduce search space while still catching
  # misspelled genera (most genus typos preserve the first 2 characters).
  # This fallback handles few names (<5% of fuzzy candidates), so the
  # full backbone materialization via get_fuzzy_bb is acceptable.
  query_df <- data.frame(
    row_idx = unmatched_rows[valid],
    cleaned_name = cleaned_names[valid],
    query_prefix = tolower(substr(cleaned_names[valid], 1L, 2L)),
    stringsAsFactors = FALSE
  )

  tmp_query <- tempfile(fileext = ".vtr")
  on.exit(unlink(tmp_query), add = TRUE)
  vectra::write_vtr(query_df, tmp_query)

  by_vec <- stats::setNames(col_map$name, "cleaned_name")
  block_vec <- stats::setNames("key_prefix", "query_prefix")

  fuzzy_bb <- get_fuzzy_bb(vtr_path, col_map)
  prefix_expr <- substitute(
    tolower(substr(COL, 1L, 2L)),
    list(COL = as.name(col_map$name))
  )
  # vectra::mutate() captures its dots literally (substitute(alist(...))) and
  # resolves bare names against the schema. Splice the prefix expression into
  # the mutate() call and evaluate, so vectra receives the built key_prefix
  # formula.
  right_prefixed <- eval(bquote(
    vectra::mutate(vectra::tbl(fuzzy_bb), key_prefix = .(prefix_expr))
  ))

  # As in fuzzy_match_via_join: an empty result from no candidate within
  # `threshold` is a normal 0-row return, not an error. Surface a genuine engine
  # error as a warning instead of masquerading it as "no fuzzy matches".
  matches <- tryCatch(
    vectra::fuzzy_join(
      vectra::tbl(tmp_query),
      right_prefixed,
      by = by_vec,
      method = method,
      max_dist = vectra_max_dist(threshold),
      block_by = block_vec,
      n_threads = 4L
    ) |> vectra::collect(),
    error = function(e) {
      warning(sprintf("fuzzy matching failed: %s", conditionMessage(e)),
              call. = FALSE)
      data.frame()
    }
  )

  matches <- filter_by_raw_edits(matches, threshold, "cleaned_name", col_map$name)
  if (!is.null(fuzzy_filter)) {
    matches <- fuzzy_filter(matches, names_df, col_map$name, vtr_path)
  }

  if (nrow(matches) > 0L) {
    matches <- standardize_pick_cols(matches, col_map)
    matches <- filter_fuzzy_by_region(matches, region, range_mode)
  }

  if (nrow(matches) > 0L) {
    best <- pick_best_vec(matches)
    idx <- best$row_idx
    result <- write_match_rows(result, idx, best, col_map)
    result$match_type[idx] <- "fuzzy"
    result$fuzzy_dist[idx] <- best$fuzzy_dist
  }

  result
}


#' Genera written out in full in a set of cleaned names
#'
#' Multi-letter first tokens carrying no abbreviating period. These are what
#' an abbreviated genus is read against, under the convention of abbreviating
#' a genus only after spelling it out once.
#'
#' @param cleaned Character vector of cleaned names (`clean_names()$cleaned`).
#' @return Lowercased character vector of genera, possibly empty.
#' @noRd
spelled_genera <- function(cleaned) {
  first_tok <- sub(" .*", "", cleaned)
  tolower(first_tok[!is.na(first_tok) & nchar(first_tok) > 1L &
                    !grepl(".", first_tok, fixed = TRUE)])
}


#' Resolve abbreviated-genus names via genus initial plus epithet
#'
#' Handles inputs such as `"Q. robur"`, where the genus is given as a single
#' initial. These never match the exact or genus-blocked fuzzy passes, because
#' no genus is literally named `"Q."`. This stage restricts the backbone to
#' rows whose genus starts with the initial and whose specific epithet matches,
#' then resolves only when that yields a single accepted taxon. When two or
#' more genera with the initial share the epithet the abbreviation is genuinely
#' ambiguous: the row is left unmatched (`match_type` stays `NA`, becoming
#' `"none"`) with the candidate accepted IDs in `accepted_ids` and their number
#' in `n_ids`, rather than guessing a genus.
#'
#' Disambiguation prefers a genus the author spelled out in full elsewhere in
#' the same input (the convention of abbreviating after first mention): when a
#' candidate genus also appears unabbreviated in the batch, only those
#' candidates are kept. That context is a property of the query, not of a
#' backbone, so it is computed once from the whole input and passed in: a
#' fallback chain hands each later backbone only the names still unmatched, and
#' deriving it here would hide a genus an earlier backbone had already answered.
#'
#' @param backend A taxify_backend object (supplies `col_map`).
#' @param result The match result data.frame (from match_exact).
#' @param names_df Data.frame from `clean_names()`, carrying `genus_abbrev`.
#' @param vtr_path Path to the compiled backbone .vtr file.
#' @param genus_context Genera written out in full anywhere in the whole query,
#'   from `spelled_genera()`. `NULL` derives it from `names_df` alone.
#' @return The updated result data.frame.
#' @noRd
match_abbrev_genus <- function(backend, result, names_df, vtr_path,
                               genus_context = NULL) {
  col_map <- backend$col_map
  if (is.null(names_df$genus_abbrev)) return(result)

  rows <- which(is.na(result$match_type) & !is.na(result$input_name) &
                names_df$genus_abbrev %in% TRUE)
  if (length(rows) == 0L) return(result)

  cleaned <- names_df$cleaned[rows]
  initial <- tolower(substr(cleaned, 1L, 1L))
  epithet <- tolower(sub("^\\S+\\s+(\\S+).*$", "\\1", cleaned))

  spelled <- genus_context %||% spelled_genera(names_df$cleaned)

  blk <- backbone_block(vtr_path)

  # Pull candidate rows by epithet via the same block-lookup the exact pass
  # uses, then constrain each query to its genus initial in R.
  cand_all <- vectra::block_lookup(blk, col_map$epithet, unique(epithet),
                                   ci = TRUE)
  if (nrow(cand_all) == 0L) return(result)

  # A row whose genus field is empty (ITIS leaves it empty on many species
  # rows) takes its genus from the first word of its name.
  cand_genus   <- cand_all[[col_map$genus]]
  no_genus     <- is.na(cand_genus) | !nzchar(cand_genus)
  cand_genus[no_genus] <- sub(" .*$", "", cand_all[[col_map$name]][no_genus])
  cand_genus   <- tolower(cand_genus)
  cand_initial <- substr(cand_genus, 1L, 1L)
  cand_epithet <- tolower(cand_all[[col_map$epithet]])
  # The epithet lookup also returns the infraspecific names built on that
  # species; "Q. robur" names the binomial, not Quercus robur subsp. robur, so a
  # candidate has to have as many words as the query.
  n_words <- function(s) lengths(strsplit(trimws(s), "\\s+"))
  cand_words  <- n_words(cand_all[[col_map$name]])
  query_words <- n_words(cleaned)

  cand_list <- vector("list", length(rows))
  for (k in seq_along(rows)) {
    # A row still lacking a genus or epithet is no candidate.
    hit <- (cand_initial == initial[k] & cand_epithet == epithet[k] &
            cand_words == query_words[k]) %in% TRUE
    if (!any(hit)) next
    cand <- cand_all[hit, , drop = FALSE]

    if (length(spelled)) {
      in_list <- cand_genus[hit] %in% spelled
      if (any(in_list)) cand <- cand[in_list, , drop = FALSE]
    }

    cand$row_idx <- rows[k]
    cand_list[[k]] <- cand
  }
  matches <- do.call(rbind, cand_list)
  if (is.null(matches) || nrow(matches) == 0L) return(result)

  # Score per query: resolve the unambiguous ones, flag the rest without guessing.
  best <- pick_best_vec(standardize_pick_cols(matches, col_map))
  ambiguous <- best$is_ambiguous %in% TRUE

  ok_idx <- best$row_idx[!ambiguous]
  if (length(ok_idx)) {
    keep <- matches$row_idx %in% ok_idx
    result <- fill_compiled_matches(result, matches[keep, , drop = FALSE],
                                    "abbrev", col_map)
  }

  if (any(ambiguous)) {
    amb <- best[ambiguous, , drop = FALSE]
    result$n_ids[amb$row_idx]        <- amb$n_ids
    result$accepted_ids[amb$row_idx] <- amb$accepted_ids
  }

  result
}


#' Resolve a backbone name to its S3 backend object
#'
#' A registry lookup: any name in `.backbone_registry()` is constructed by the
#' shared `make_backend()` factory. A `taxify_backend` object is returned
#' unchanged.
#'
#' This is the one crossing point between the two: a backbone name goes in, a
#' backend handle comes out. A `taxify_backend` is returned unchanged.
#'
#' @param backbone Character backbone name, or a taxify_backend object.
#' @return A taxify_backend object.
#' @noRd
resolve_backend <- function(backbone) {
  if (inherits(backbone, "taxify_backend")) return(backbone)
  make_backend(backbone)
}


# ------------------------------------------------------------------
# Helpers
# ------------------------------------------------------------------

#' Create an empty match result data.frame
#'
#' @param n Integer. Number of rows.
#' @param hierarchy Names of the hierarchy columns a syntaxon backbone writes
#'   (`col_map$hierarchy`), added after the standard columns; `NULL` for none.
#' @return A data.frame with all match columns initialized to NA.
#' @noRd
empty_match_result <- function(n, hierarchy = NULL) {
  out <- data.frame(
    input_name        = character(n),
    matched_name      = NA_character_,
    accepted_name     = NA_character_,
    taxon_id          = NA_character_,
    accepted_id       = NA_character_,
    rank              = NA_character_,
    family            = NA_character_,
    genus             = NA_character_,
    epithet           = NA_character_,
    authorship        = NA_character_,
    accepted_authorship = NA_character_,
    is_synonym        = NA,
    taxonomic_status  = NA_character_,
    is_hybrid         = NA,
    match_type        = NA_character_,
    fuzzy_dist        = NA_real_,
    n_ids             = NA_integer_,
    accepted_ids      = NA_character_,
    pick_basis        = NA_character_,
    backbone          = NA_character_,
    backbone_version  = NA_character_,
    stringsAsFactors  = FALSE
  )
  for (h in hierarchy) out[[h]] <- rep(NA_character_, n)
  out
}


#' Check if a compiled backbone has precomputed columns
#'
#' Used by `ensure_backbone()` to detect old-format backbones that need
#' re-download.
#'
#' @param vtr_path Path to the .vtr file.
#' @return Logical. TRUE if the backbone has precomputed columns.
#' @noRd
is_compiled_backbone <- function(vtr_path) {
  tryCatch("accepted_name" %in% vtr_schema(vtr_path),
           error = function(e) FALSE)
}
