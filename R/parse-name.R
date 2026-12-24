# ---- Name parsing: structured decomposition without matching ----
#
# taxify() cleans a name and matches it. parse_name() stops at the cleaning
# step and hands back the parts: genus, specific epithet, infraspecific rank +
# epithet, authorship, hybrid status, and any open-nomenclature qualifier. It is
# the door for callers who want the decomposition itself (the way
# rgbif::name_parse or gnparser do) rather than a backbone match. It reuses the
# same cleaning pipeline the matcher runs, so a name parses the way it matches.


# Infraspecific rank markers: qualifiers that name a rank below species, as
# opposed to the open-nomenclature qualifiers (cf./aff./sp./agg./s.l.). Kept as
# canonical tokens (the form clean_names() records in `qualifier`).
.infra_rank_markers <- c("subsp.", "var.", "f.", "subvar.", "subf.",
                         "convar.", "cv.", "pv.", "f.sp.")

# Raw source spellings of the infraspecific rank markers, drawn from the same
# qualifier vocabulary clean_names() folds (the map keys whose canonical form is
# a below-species rank in .infra_rank_markers). Longest-first so an alternation
# prefers "subspecies" over "subsp". These are the tokens a rank-insensitive key
# drops.
.infra_marker_spellings <- local({
  raw <- names(.qualifier_canon_map)[.qualifier_canon_map %in% .infra_rank_markers]
  raw[order(-nchar(raw))]
})

# A rank marker sitting between the specific and infraspecific epithets: one of
# the spellings (plus the spaced "f. sp." forma-specialis form) then an optional
# trailing period and the whitespace before the next epithet. The `(?<=\s)`
# lookbehind anchors it after a preceding space, so the genus (the leading
# token) is never touched.
.infra_marker_mid_pattern <- paste0(
  "(?<=\\s)(",
  paste(c(.infra_marker_spellings, "f\\.?\\s*sp"), collapse = "|"),
  ")\\.?\\s+"
)

#' Alternative rank-marker renderings of an infraspecific name
#'
#' GBIF's backbone renders an infraspecific taxon's accepted name without its
#' rank connecting term (`Erica tenella var. tenella` becomes
#' `Erica tenella tenella`), where every other backbone and botanical source
#' keeps the marker. To reach the same taxon across that mismatch, this drops
#' the marker to the bare trinomial and re-inserts each canonical marker before
#' the infraspecific epithet, so two names that differ only by their rank marker
#' (or by one having dropped it) are reachable from either side. The original
#' name is excluded -- it is the form a direct join already tried. A name with
#' no infraspecific structure (fewer than three tokens once the marker is
#' removed, i.e. a bare genus or binomial) yields none.
#'
#' @param nm Character scalar. One canonical name.
#' @return Character vector of alternative renderings (possibly empty).
#' @noRd
.infra_marker_variants <- function(nm) {
  if (is.na(nm) || !nzchar(nm)) return(character(0L))
  base <- gsub(.infra_marker_mid_pattern, "", nm, perl = TRUE, ignore.case = TRUE)
  base <- trimws(gsub("\\s+", " ", base))
  toks <- strsplit(base, " ", fixed = TRUE)[[1L]]
  if (length(toks) < 3L) return(character(0L))
  head_toks <- toks[-length(toks)]
  infra     <- toks[length(toks)]
  markerful <- vapply(.infra_rank_markers, function(m)
    paste(c(head_toks, m, infra), collapse = " "), character(1L),
    USE.NAMES = FALSE)
  setdiff(unique(c(base, markerful)), nm)
}


#' Capture the authorship of a taxonomic name (vectorized)
#'
#' Returns the authorship string a name carries -- the part the cleaning
#' pipeline strips before matching. Uses the same parenthesized- and
#' trailing-author patterns as `clean_names()`, so what this captures is exactly
#' what matching discards. Qualifiers (including infraspecific rank markers) and
#' hybrid signs are removed first so they are never mistaken for an author.
#'
#' Trailing authorship is captured (`(L.) H.Karst.`); an author interleaved
#' before an infraspecific marker (`Poa pratensis L. subsp. angustifolia`) is
#' not fully separated -- the trailing combination author wins. This is the
#' shape that distinguishes homonyms, which is what the authorship tiebreak in
#' matching needs.
#'
#' @param x Character vector of names.
#' @return Character vector of authorship strings; `NA` where none is present.
#' @noRd
parse_authorship_vec <- function(x) {
  n <- length(x)
  s <- trimws(gsub("?", " ", as.character(x), fixed = TRUE))
  na_in <- is.na(x) | !nzchar(s)

  # Normalize the multiplication-sign mojibake clean_names() also handles, then
  # drop hybrid signs so a nothotaxon marker is never read as an author.
  s <- gsub("\u00c3\u0097", "\u00d7", s, fixed = TRUE)
  s <- gsub("\u00c3\u2014", "\u00d7", s, fixed = TRUE)
  s <- gsub("\u00d7", " ", s, fixed = TRUE)
  s <- gsub("(^|\\s)[xX](\\s|$)", " ", s, perl = TRUE)

  # Leading determination prefix (Cf./Aff.) qualifies the genus, not an author.
  s <- sub("^(cf|aff)\\b\\.?\\s+", "", s, perl = TRUE, ignore.case = TRUE)

  # Strip every qualifier token (open-nomenclature + infraspecific rank
  # markers) so "var."/"subsp." are not seen as authors.
  for (mw in .concept_multiword) {
    s <- gsub(mw$pat, " ", s, perl = TRUE, ignore.case = TRUE)
  }
  s <- gsub(.qualifier_pattern, " ", s, perl = TRUE)
  s <- gsub("\\s+", " ", trimws(s))

  # The specific epithet is the token after the genus whatever its case, the
  # reading strip_trailing_authorship() gives it, so the epithet of an all-caps
  # or Title-Case legacy binomial ("PINUS ABIES L.") is never read as the
  # author. From the third token on, the citation starts at the first token that
  # is not an epithet: in a lowercase name any token carrying an uppercase
  # letter, a period, a bracket, or "&"; in an upper/Title-case name, where case
  # cannot separate the two, only a token carrying a period, a bracket, a digit
  # or "&". Everything from there to the end is the citation, which captures
  # multi-word and internal-capital authors ("(L.) H.Karst.", "(Siebold &
  # Zucc.) Carriere"). A genus followed directly by an author-shaped token
  # ("Rosa L.") has no epithet and the citation starts at token two. A trailing
  # author interleaved before an infraspecific marker is the known limit
  # (documented in the roxygen).
  out <- vapply(seq_len(n), function(i) {
    if (na_in[i]) return(NA_character_)
    toks <- strsplit(s[i], " ", fixed = TRUE)[[1L]]
    toks <- toks[nzchar(toks)]
    if (length(toks) < 2L) return(NA_character_)
    is_word  <- grepl(.epithet_word_pattern, toks, perl = TRUE)
    is_lower <- grepl(.lower_word_pattern, toks, perl = TRUE)
    start <- NA_integer_
    if (!is_word[2L]) {
      start <- 2L
    } else if (length(toks) >= 3L) {
      later  <- 3:length(toks)
      author <- if (is_lower[2L]) !is_lower[later] else !is_word[later]
      if (any(author)) start <- later[which(author)[1L]]
    }
    if (is.na(start)) return(NA_character_)
    paste(toks[start:length(toks)], collapse = " ")
  }, character(1L))
  out
}


#' Normalize an authorship string for comparison
#'
#' Folds the spelling latitude of author citations to a comparison key:
#' lowercased, diacritics stripped, and spaces / periods removed, so `"L."`,
#' `"L"`, and `"l."` all compare equal, and `"(Siebold & Zucc.) Carriere"`
#' becomes `"(siebold&zucc)carriere"`. Used by the authorship tiebreak.
#'
#' @param x Character vector of authorship strings.
#' @return Character vector of comparison keys (`NA` in, `NA` out).
#' @noRd
normalize_authorship <- function(x) {
  y <- .strip_accents(tolower(trimws(as.character(x))))
  y <- gsub("[. ]", "", y)
  y[is.na(x) | !nzchar(y)] <- NA_character_
  y
}


#' Parse taxonomic names into their structural parts
#'
#' Decomposes each name into genus, specific epithet, infraspecific rank and
#' epithet, authorship, hybrid status, and any open-nomenclature qualifier,
#' without matching against a backbone. Where [taxify()] cleans a name and then
#' resolves it, `parse_name()` returns the cleaning step itself (the parts of
#' the name) for callers who need the decomposition rather than a match (the
#' role `rgbif::name_parse()` or gnparser fill). The same cleaning pipeline the
#' matcher uses drives the parse, so a name breaks apart the way it matches.
#'
#' @param x Character vector of taxonomic names.
#' @param code Character. The nomenclature the names follow: `"taxon"`
#'   (default; botanical and zoological names) or `"syntaxon"` (vegetation
#'   units under the International Code of Phytosociological Nomenclature,
#'   the names a syntaxon backbone such as `"evc"` matches; see [taxify()]).
#'
#' @return For `code = "taxon"`, a data.frame with one row per input name and
#'   columns:
#' \describe{
#'   \item{input_name}{The original name as supplied.}
#'   \item{genus}{The genus (first token), or a single-letter initial for an
#'     abbreviated genus (`"Q. robur"`). `NA` for an unresolvable hybrid
#'     formula.}
#'   \item{specific_epithet}{The specific epithet, or `NA` for a bare genus.}
#'   \item{infrasp_rank}{The infraspecific rank marker (`"subsp."`, `"var."`,
#'     `"f."`, ...) when the name has one, else `NA`.}
#'   \item{infrasp_epithet}{The infraspecific epithet, else `NA`.}
#'   \item{authorship}{The authorship the name carries (trailing form, e.g.
#'     `"(L.) H.Karst."`), or `NA`.}
#'   \item{qualifier}{Any open-nomenclature / uncertainty qualifier (`"cf."`,
#'     `"aff."`, `"sp."`, `"agg."`, `"s.l."`, ...), canonicalized, or `NA`.
#'     Infraspecific rank markers are reported in `infrasp_rank`, not here.}
#'   \item{is_hybrid}{Logical. Was a hybrid marker detected?}
#'   \item{hybrid_type}{`"nothogenus"`, `"nothospecies"`, `"formula"`, or `NA`.}
#'   \item{rank}{`"genus"`, `"species"`, `"infraspecies"`, `"hybrid_formula"`,
#'     or `NA` for an empty input.}
#'   \item{canonical}{The cleaned name used for matching (genus plus epithets
#'     and any infraspecific rank marker in its canonical spelling, qualifiers
#'     and authorship removed, hybrid sign dropped). `NA` for a hybrid formula,
#'     which is not a single taxon.}
#' }
#'
#' For `code = "syntaxon"`, a data.frame with one row per input name and
#' columns:
#' \describe{
#'   \item{input_name}{The original name as supplied.}
#'   \item{code}{A national or database code written in front of the name
#'     (`"TDA - Arrhenatherion elatioris"`, `"41BB03 - Tilio-Carpinetum"`), or
#'     `NA`.}
#'   \item{name}{The syntaxon name without author or annotations, the form
#'     the matcher looks up. Where a record names several units, the most
#'     specific rank-labelled one (`"all. X, ord. Y"`), else the first.}
#'   \item{authorship}{The author citation (`"(Oberd. 1957) Passarge 1964"`),
#'     or `NA`.}
#'   \item{rank}{The rank the name's suffix denotes: `"class"` (-etea),
#'     `"order"` (-etalia), `"alliance"` (-ion), `"suballiance"` (-enion),
#'     `"association"` (-etum), `"subassociation"` (a trailing -etosum),
#'     `"subclass"`, `"suborder"`, or `NA`.}
#'   \item{qualifier}{`"?"` for a doubtful assignment, `"cf."`, `"s.l."`,
#'     `"s.str."`, or `NA`.}
#'   \item{name_status}{Nomenclatural annotations after the citation
#'     (`"nom. inval. (5a)"`, `"(syntax.syn.)"`, `"(Regionalverband)"`), or
#'     `NA`.}
#' }
#'
#' @seealso [taxify()] to match a name; `parse_name()` exposes the same internal
#'   cleaning pipeline the matcher runs.
#'
#' @examples
#' parse_name(c("Quercus robur L.",
#'              "Poa annua var. annua",
#'              "Q. robur",
#'              "Pinus cf. sylvestris",
#'              "Salix alba x Salix fragilis"))
#'
#' parse_name(c("Caricenion gracilis (Neuhausl 1959) Oberd. et al. 1967",
#'              "TDA - Arrhenatherion elatioris",
#'              "Conioselinion tatarici Golub et al. 2003 nom. inval. (5a)"),
#'            code = "syntaxon")
#'
#' @family Match and inspect names
#' @export
parse_name <- function(x, code = c("taxon", "syntaxon")) {
  if (!is.character(x)) {
    stop("x must be a character vector.", call. = FALSE)
  }
  code <- match.arg(code)
  if (code == "syntaxon") return(parse_syntaxon(x))
  n <- length(x)
  empty <- data.frame(
    input_name = character(0L), genus = character(0L),
    specific_epithet = character(0L), infrasp_rank = character(0L),
    infrasp_epithet = character(0L), authorship = character(0L),
    qualifier = character(0L), is_hybrid = logical(0L),
    hybrid_type = character(0L), rank = character(0L),
    canonical = character(0L), stringsAsFactors = FALSE
  )
  if (n == 0L) return(empty)

  cl   <- clean_names(x)
  auth <- parse_authorship_vec(x)
  canon <- cl$cleaned

  # An ICN rank stays in the cleaned name and is reported in `infra_rank`; the
  # infrasubspecific markers (cv., pv., f.sp.) are stripped as qualifiers.
  q_infra  <- !is.na(cl$qualifier) & cl$qualifier %in% .infra_rank_markers
  is_infra <- !is.na(cl$infra_rank) | q_infra

  # Token split of the canonical (matching) form.
  tok  <- strsplit(ifelse(is.na(canon), "", canon), " ", fixed = TRUE)
  ntok <- lengths(tok)
  genus <- vapply(tok, function(t) if (length(t) >= 1L && nzchar(t[1L])) t[1L]
                  else NA_character_, character(1L))
  specific_epithet <- vapply(tok, function(t) if (length(t) >= 2L) t[2L]
                             else NA_character_, character(1L))
  last_tok <- vapply(tok, function(t) if (length(t)) t[length(t)]
                     else NA_character_, character(1L))

  infrasp_epithet <- ifelse(is_infra & ntok >= 3L, last_tok, NA_character_)
  infrasp_rank    <- ifelse(!is.na(cl$infra_rank), cl$infra_rank,
                            ifelse(q_infra, cl$qualifier, NA_character_))
  # Open-nomenclature qualifier is everything that is not a rank marker.
  qualifier <- ifelse(q_infra, NA_character_, cl$qualifier)

  is_formula <- !is.na(cl$hybrid_type) & cl$hybrid_type == "formula"
  # A two-parent cross is not a single taxon; its author "citation" is spurious.
  auth[is_formula] <- NA_character_
  rank <- rep(NA_character_, n)
  rank[!is.na(canon) & ntok == 1L] <- "genus"
  rank[!is.na(canon) & ntok >= 2L & !is_infra] <- "species"
  rank[is_infra] <- "infraspecies"
  rank[is_formula] <- "hybrid_formula"
  # A genus-only qualifier collapse (e.g. "Quercus sp.") is a genus.
  rank[cl$genus_only] <- "genus"

  data.frame(
    input_name            = x,
    genus            = genus,
    specific_epithet = specific_epithet,
    infrasp_rank     = infrasp_rank,
    infrasp_epithet  = infrasp_epithet,
    authorship       = auth,
    qualifier        = qualifier,
    is_hybrid        = cl$is_hybrid,
    hybrid_type      = cl$hybrid_type,
    rank             = rank,
    canonical        = canon,
    stringsAsFactors = FALSE
  )
}
