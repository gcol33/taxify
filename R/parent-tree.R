# ---- Parent links: the classification as a tree ----
#
# Most backbones store the higher classification denormalized, one column per
# Linnaean rank (kingdom ... genus), and upstream() / downstream() read those
# columns. A backbone that also writes `parent_name_usage_id` on its accepted
# rows (EuroSL) stores the tree itself, with every rank it uses: aggregates,
# sections, subgenera, tribes. Walking those links reaches the ranks no column
# holds.


#' Does a backbone store parent links?
#'
#' @param schema Character vector of the backbone's column names.
#' @return Logical scalar.
#' @noRd
has_parent_links <- function(schema) {
  "parent_name_usage_id" %in% schema
}


#' Ancestors of an accepted taxon, walking parent links
#'
#' @param bb Backbone `.vtr` path.
#' @param id The accepted taxon's `taxon_id`.
#' @param max_depth Integer. Hops before the walk stops, which also ends a
#'   cycle in the source.
#' @return A data.frame with `taxon_id`, `canonical_name`, `taxon_rank`, one
#'   row per ancestor, nearest first. Zero rows when the taxon has no parent.
#' @noRd
parent_ancestors <- function(bb, id, max_depth = 50L) {
  cols <- c("taxon_id", "canonical_name", "taxon_rank", "parent_name_usage_id")
  out <- vector("list", max_depth)
  seen <- id
  n <- 0L
  row <- backbone_join(bb, id, bb_key = "taxon_id", select_cols = cols)
  for (i in seq_len(max_depth)) {
    if (is.null(row) || nrow(row) == 0L) break
    parent <- row$parent_name_usage_id[[1L]]
    if (is.na(parent) || !nzchar(parent) || parent %in% seen) break
    row <- backbone_join(bb, parent, bb_key = "taxon_id", select_cols = cols)
    if (is.null(row) || nrow(row) == 0L) break
    n <- n + 1L
    out[[n]] <- data.frame(taxon_id = parent,
                           canonical_name = row$canonical_name[[1L]],
                           taxon_rank = row$taxon_rank[[1L]],
                           stringsAsFactors = FALSE)
    seen <- c(seen, parent)
  }
  if (n == 0L) {
    return(data.frame(taxon_id = character(0L), canonical_name = character(0L),
                      taxon_rank = character(0L), stringsAsFactors = FALSE))
  }
  res <- do.call(rbind, out[seq_len(n)])
  rownames(res) <- NULL
  res
}


#' Accepted descendants of a set of taxa, walking parent links
#'
#' Reads the parent link of every accepted row once and follows it breadth
#' first from `ids`, so a taxon at any rank (an aggregate, a section) reaches
#' every accepted taxon beneath it.
#'
#' @param bb Backbone `.vtr` path.
#' @param ids `taxon_id` values of the taxa to start from.
#' @param sel_cols Columns to return.
#' @return The collected accepted rows beneath `ids` (`ids` themselves
#'   excluded), with `sel_cols`; `NULL` when there are none.
#' @noRd
parent_descendants <- function(bb, ids, sel_cols) {
  cols <- unique(c(sel_cols, "taxon_id", "parent_name_usage_id"))
  acc <- tryCatch(
    vectra::tbl(bb) |>
      vectra::filter(is_synonym == FALSE) |>
      vectra::select(!!!lapply(cols, as.name)) |>
      vectra::collect(),
    error = function(e) NULL)
  if (is.null(acc) || nrow(acc) == 0L) return(NULL)

  keep <- logical(nrow(acc))
  frontier <- unique(ids[!is.na(ids)])
  reached <- frontier
  while (length(frontier) > 0L) {
    hit <- which(!keep & acc$parent_name_usage_id %in% frontier &
                   !acc$taxon_id %in% reached)
    if (length(hit) == 0L) break
    keep[hit] <- TRUE
    frontier <- unique(acc$taxon_id[hit])
    reached <- c(reached, frontier)
  }
  if (!any(keep)) return(NULL)
  acc[keep, intersect(sel_cols, names(acc)), drop = FALSE]
}
