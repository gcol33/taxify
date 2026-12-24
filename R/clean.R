# ---- Name cleaning pipeline ----
#
# Runs on the user's input vector (small), not the backbone (large).
# The backbone is already clean \u2014 this prepares user names for matching.

# The ICN infraspecific ranks, which are part of a name rather than a qualifier
# on it. Raw spelling (lowercased, period dropped) -> the form the name keeps.
# Backbones render the notho- ranks in full, so those keep their own token; the
# base rank they fold to is `.infra_rank_base`.
.infra_rank_canon <- c(
  subsp = "subsp.", subspecies = "subsp.", ssp = "subsp.",
  nssp = "nothosubsp.", nothosubsp = "nothosubsp.", nothossp = "nothosubsp.",
  var = "var.", nvar = "nothovar.", nothovar = "nothovar.",
  subvar = "subvar.", convar = "convar.",
  f = "f.", fo = "f.", forma = "f.",
  subf = "subf.", subforma = "subf."
)
.infra_rank_base <- c(nothosubsp. = "subsp.", nothovar. = "var.")

# A whole token that is one of those spellings, any case, optional period.
.infra_rank_token_pattern <- paste0(
  "^(", paste(names(.infra_rank_canon), collapse = "|"), ")\\.?$")

# Qualifier spellings (regex alternatives): determination (cf., aff., nr.),
# sensu/aggregate (s.l., s.str., agg.), open nomenclature (sp., spp., spec.,
# indet., nov.), and the infraspecific ranks (subsp./ssp./nssp., var.,
# f./fo./forma, subvar., subf., convar., notho- variants, cv., pv.). Every
# spelling folds to one canonical token via .qualifier_canon_map below.
.qualifier_spellings <- c(
  "cf", "aff", "nr", "s\\.l", "s\\.str", "sp", "spp", "spec", "species",
  "subsp", "subspecies", "nssp", "ssp", "nothosubsp", "nothossp",
  "var", "nothovar", "nvar", "subvar", "convar",
  "f", "fo", "forma", "subf", "subforma",
  "cv", "indet", "nov", "pv", "gr", "group",
  "auct", "sensu", "non", "nec", "vel", "agg", "aggr", "sect")

#' Regex matching any of a set of qualifier spellings as a whole word
#'
#' The spelling, an optional trailing period, then a space or the end of the
#' string, so a spelling never matches inside an epithet.
#'
#' @param spellings Character vector of regex alternatives.
#' @return A PCRE pattern string.
#' @noRd
qualifier_word_pattern <- function(spellings) {
  paste0("\\b(", paste(spellings, collapse = "|"), ")\\.?(?=\\s|$)")
}

.qualifier_pattern <- qualifier_word_pattern(.qualifier_spellings)

# The open-nomenclature, determination and sensu qualifiers: every spelling
# that is not an infraspecific rank, which clean_names() keeps in the name.
.nonrank_qualifier_pattern <- qualifier_word_pattern(
  setdiff(.qualifier_spellings, names(.infra_rank_canon)))

# Parenthesized authorship: (L.), (Aiton) etc.
.author_parens_pattern <- "\\([A-Z][a-z\u00e9.&\\s]*\\)"

# A plain Latin letter-word: an initial letter then one or more letters (either
# case, Latin-1 accents) or a hyphen -- minimum length 2, and no period, "&",
# bracket, digit, or lone initial. Case-agnostic, so a Title-Case or all-caps
# legacy epithet ("Robur", "ROBUR") still qualifies. A token failing this
# ("L.", "DC.", "H.Karst.", "A.Gray", a bare "L") is authorship, never an
# epithet. A question mark or U+FFFD after the initial stands for a character
# lost in transcoding ("r?bur"), so the word is still one; doubt marks at a
# token's edge are gone by then (drop_doubt_marks()). Classes kept as \uXXXX to
# keep the source ASCII.
.epithet_word_pattern <- "^[A-Za-z][A-Za-z\u00c0-\u00ff?\ufffd-]+$"
# An all-lowercase word: reads the name's case regime and spots a Capitalized
# trailing author in an otherwise-lowercase name.
.lower_word_pattern <- "^[a-z\u00df-\u00ff?\ufffd-]+$"
# Lowercase words that join the authors of a citation ("Mill. ex Loud.",
# "Hook. et Arn.", "Kuntze in Engl.") and are never an epithet.
.citation_connectives <- c("ex", "et", "in", "and", "apud")
# What follows an author and never an epithet: one of those connectives, an
# ampersand, or the year of publication.
.citation_follower_pattern <- paste0(
  "^(&|", paste(.citation_connectives, collapse = "|"),
  "|\\(?1[7-9][0-9]{2}\\)?|\\(?20[0-9]{2}\\)?)[,.:]?$")
# Particles that open a surname ("de Laubenfels", "van der Hoeven", "De Broyer").
.surname_particles <- c("de", "del", "della", "den", "der", "des", "di", "do",
                        "dos", "du", "la", "le", "van", "vande", "von", "zu",
                        "zur")

#' Drop the question marks that flag a doubtful determination
#'
#' A question mark at the edge of a token ("Quercus robur?", "Quercus ?robur",
#' "Quercus ? robur") marks doubt and is replaced by a space: left on the
#' epithet it makes that token author-shaped, and the name would reduce to its
#' genus. A question mark inside a word ("Sch?nus") stands for a character lost
#' in transcoding, so it stays and the word remains one token.
#'
#' @param x Character vector of names.
#' @return `x` with token-edge question marks replaced by a space.
#' @noRd
drop_doubt_marks <- function(x) {
  gsub("(?<!\\S)\\?+|\\?+(?!\\S)", " ", x, perl = TRUE)
}

#' Locate the question marks that flag a doubtful determination
#'
#' The position follows open nomenclature: a mark before the name or on its
#' first word ("?Quercus robur", "Quercus? robur") doubts the genus, any other
#' ("Quercus ?robur", "Quercus robur?") the species.
#'
#' @param x Character vector of names.
#' @return Character vector: `"genus"`, `"species"`, or `NA` for a name without
#'   a token-edge question mark.
#' @noRd
doubt_position <- function(x) {
  pos <- rep(NA_character_, length(x))
  pos[grepl("(?<!\\S)\\?|\\?(?!\\S)", x, perl = TRUE)] <- "species"
  pos[grepl("^\\s*([xX\u00d7]\\s+)?(\\?|\\S+\\?(?!\\S))", x, perl = TRUE)] <- "genus"
  pos
}

# ---- Lexing marks ----
#
# clean_names() does not delete the parts of a name it sets aside (qualifiers,
# parenthesized authors); it replaces them with marked tokens, so one token
# walk (split_name_authorship()) can read both the name and the author
# citation off the same string. Control characters cannot occur in a name.
.lex_qualifier   <- "\x01"  # a qualifier ("cf.", "agg.", "auct.")
.lex_designation <- "\x02"  # a qualifier that opens an informal designation
.lex_paren       <- "\x03"  # prefix of a parenthesized author held as one token
.lex_space       <- "\x04"  # a space inside such a parenthesized author
.lex_marks_class <- "[\x01-\x04]"

#' Hold simple parenthesized authors as single marked tokens
#'
#' "(L.)" and "(Aiton ex Sm.)" become one token each, prefixed with
#' `.lex_paren`, so the token walk can step over them when it reads the name
#' and still return them as part of the citation.
#'
#' @param s Character vector.
#' @return `s` with every match of `.author_parens_pattern` marked.
#' @noRd
mark_paren_authors <- function(s) {
  hit <- grepl(.author_parens_pattern, s, perl = TRUE)
  if (!any(hit)) return(s)
  out <- gsub(paste0("(", .author_parens_pattern, ")"),
              paste0(" ", .lex_paren, "\\1 "), s[hit], perl = TRUE)
  # One pass replaces one inner space per parenthesis.
  inner <- paste0("(", .lex_paren, "\\([^)\\s]*)\\s")
  while (any(grepl(inner, out, perl = TRUE))) {
    out <- gsub(inner, paste0("\\1", .lex_space), out, perl = TRUE)
  }
  s[hit] <- out
  s
}

#' Split a lexed name into the name and its author citation (token-based)
#'
#' The specific epithet is the token immediately after the genus and is kept
#' whatever its case, so a Title-Case or all-caps legacy binomial ("Quercus
#' Robur", "QUERCUS ROBUR", "Panthera Leo") is never mistaken for a genus plus
#' author; a genus followed instead by an author-shaped token ("Rosa L.")
#' reduces to the bare genus. A plain word after the genus is an author when
#' what follows it shows so: a Capitalized word before "&", "ex", "in" or a year
#' ("Abatia Ruiz & Pav.", "Rosa Linnaeus 1753"), and a surname particle before
#' a Capitalized word ("Aaata de Laubenfels, 1930"). So does a capital inside
#' the word ("Abbotia McCook"). From the third token on, further epithets
#' (infraspecific) are kept and author citations dropped. Epithet and author
#' are told apart by case regime: when the specific epithet is lowercase
#' (standard formatting), a Capitalized later token is an author ("Rosa canina
#' dumalis Baker" -> "Rosa canina dumalis"); when the epithet is itself
#' upper/Title-case (legacy all-caps data), case cannot separate them, so only
#' a token carrying a period, "&", or a bracket starts an author.
#'
#' An infraspecific rank marker followed by an epithet is part of the name: it
#' is kept, in its canonical spelling (`ssp.` and `Var.` become `subsp.` and
#' `var.`), and it ends any author citation before it, so "Poa annua L. subsp.
#' exilis" keeps its subspecies. A marker with no epithet after it is not a
#' rank (the "f." of "L. f." is filius), and neither is one followed by a
#' citation connective ("Hallier f. ex Koord."). After an author only a marker
#' resumes the name, so the lowercase particles of a citation ("ex", "de") are
#' dropped.
#'
#' Marked tokens (see the lexing marks) are not part of the name. Qualifiers
#' are stepped over. A parenthesized author is stepped over too, and opens a
#' citation: after the specific epithet only a rank marker resumes the name
#' ("Phanera involucellata (Kurz) de Wit"), and between the genus and a
#' Capitalized token it leaves a genus with its authors ("Tylosema (Schweinf.)
#' Torre & Hillc."), where before a lowercase epithet it is a subgenus
#' ("Bombus (Pyrobombus) pratorum").
#'
#' The citation is what follows the last token of the name, so it is the
#' authorship of the lowest-rank epithet: "Poa annua L. subsp. exilis (Tomm.)
#' Murb." gives "(Tomm.) Murb.", and the "L." of the species, like a subgenus
#' in parentheses, is in neither part. Qualifier tokens are left out of it,
#' as is a rank marker that is neither a filius "f." after an author nor the
#' initial "F." before one ("F. Smith, 1856"). A citation holds an uppercase
#' letter or a lowercase abbreviation ("hort.", "ined."); a remainder with
#' neither (a stray number) names no author.
#'
#' Both parts end at a designation mark: what follows "sp.", "indet." or "cv."
#' is a number, a letter or a cultivar name ("Rosa sp. 1", "Carex sp. Kenya",
#' "Malus domestica cv. Gala"), neither an epithet nor a citation.
#'
#' @param s Character vector lexed by `clean_names()`.
#' @return A list: `name`, the name with rank markers canonicalized;
#'   `infra_rank`, the base rank of the lowest marker kept (`"subsp."`,
#'   `"var."`, `"f."`, ...), `NA` where none; `authorship`, the author
#'   citation, `NA` where none.
#' @noRd
split_name_authorship <- function(s) {
  n    <- length(s)
  name <- rep(NA_character_, n)
  rank <- rep(NA_character_, n)
  auth <- rep(NA_character_, n)
  ok <- which(!is.na(s))
  if (length(ok) == 0L) {
    return(list(name = name, infra_rank = rank, authorship = auth))
  }

  # Tokenize once; every token test runs vectorized over the flat tokens.
  toks_list <- strsplit(trimws(s[ok]), "\\s+", perl = TRUE)
  lens   <- lengths(toks_list)
  flat   <- unlist(toks_list, use.names = FALSE)
  ends   <- cumsum(lens)
  starts <- ends - lens + 1L
  mark     <- substr(flat, 1L, 1L)
  stepped  <- mark %in% c(.lex_qualifier, .lex_designation, .lex_paren)
  is_word  <- grepl(.epithet_word_pattern, flat, perl = TRUE)
  is_lower <- grepl(.lower_word_pattern, flat, perl = TRUE)
  is_rank  <- grepl(.infra_rank_token_pattern, flat, perl = TRUE,
                    ignore.case = TRUE)
  is_conn  <- tolower(flat) %in% .citation_connectives
  is_filius  <- grepl("^f\\.?$", flat, perl = TRUE, ignore.case = TRUE)
  is_initial <- flat == "F."
  n_paren  <- cumsum(mark == .lex_paren)
  is_follower <- grepl(.citation_follower_pattern, flat, perl = TRUE)
  is_particle <- tolower(flat) %in% .surname_particles
  is_capital  <- grepl("^[[:upper:]]", flat)
  is_camel    <- grepl("^[[:upper:]][[:lower:]]+[[:upper:]][[:lower:]]", flat)

  # A bare genus or binomial of plain words is its own name and has no
  # citation; only the other names need the token walk.
  has  <- lens > 0L
  name[ok[!has]] <- ""
  bare <- has & lens <= 2L & !stepped[starts] & !stepped[ends] &
    (lens == 1L | (is_word[ends] & !is_camel[ends]))
  two  <- bare & lens == 2L
  name[ok[bare & !two]] <- flat[starts[bare & !two]]
  name[ok[two]] <- paste(flat[starts[two]], flat[ends[two]])

  for (k in which(has & !bare)) {
    i <- ok[k]
    # The tokens up to the first designation mark; of those, the name's own.
    all_idx <- starts[k]:ends[k]
    cut <- match(.lex_designation, mark[all_idx])
    if (!is.na(cut)) all_idx <- all_idx[seq_len(cut - 1L)]
    vis <- all_idx[!stepped[all_idx]]
    L <- length(vis)
    if (L == 0L) {
      name[i] <- ""
      next
    }
    # Token 2 is not an epithet (author-shaped, Capitalized after a
    # parenthesized author, or an author by what follows it): a genus.
    if (L == 1L || !is_word[vis[2L]] ||
        (!is_lower[vis[2L]] && n_paren[vis[2L]] > n_paren[vis[1L]]) ||
        is_camel[vis[2L]] ||
        (L > 2L &&
           ((is_particle[vis[2L]] &&
               (is_capital[vis[3L]] || is_particle[vis[3L]])) ||
            (!is_lower[vis[2L]] && is_follower[vis[3L]])))) {
      kept <- flat[vis[1L]]
      last <- vis[1L]
    } else {
      kept <- flat[vis[1:2]]
      last <- vis[2L]
      regime_lower <- is_lower[vis[2L]]
      in_author <- FALSE
      j <- 3L
      while (j <= L) {
        tj <- vis[j]
        if (n_paren[tj] > n_paren[vis[j - 1L]]) in_author <- TRUE
        if (is_rank[tj] && j < L && is_word[vis[j + 1L]] &&
            !is_conn[vis[j + 1L]] &&
            (!regime_lower || is_lower[vis[j + 1L]])) {
          mk   <- unname(.infra_rank_canon[gsub(".", "", tolower(flat[tj]),
                                                fixed = TRUE)])
          kept <- c(kept, mk, flat[vis[j + 1L]])
          last <- vis[j + 1L]
          rank[i] <- if (mk %in% names(.infra_rank_base))
            unname(.infra_rank_base[mk]) else mk
          in_author <- FALSE
          j <- j + 2L
          next
        }
        if (!is_word[tj] || is_conn[tj] || (regime_lower && !is_lower[tj])) {
          in_author <- TRUE
        } else if (!in_author) {
          kept <- c(kept, flat[tj])
          last <- tj
        }
        j <- j + 1L
      }
    }
    name[i] <- paste(kept, collapse = " ")

    tail_idx <- all_idx[all_idx > last & mark[all_idx] != .lex_qualifier]
    if (length(tail_idx)) {
      pos      <- seq_along(tail_idx)
      filius   <- is_filius[tail_idx] & pos > 1L
      initial  <- is_initial[tail_idx] & pos < length(tail_idx)
      tail_idx <- tail_idx[!is_rank[tail_idx] | filius | initial]
      if (length(tail_idx)) auth[i] <- paste(flat[tail_idx], collapse = " ")
    }
  }

  # Marking a parenthesized author set it apart from a comma that followed it.
  auth <- chartr(.lex_space, " ", gsub(.lex_paren, "", auth, fixed = TRUE))
  auth <- gsub(") ,", "),", auth, fixed = TRUE)
  names_author <- grepl("[[:upper:]]|[[:lower:]]\\.", auth)
  auth[!is.na(auth) & !names_author] <- NA_character_
  list(name = name, infra_rank = rank, authorship = auth)
}


#' Alternative lookup keys for a cleaned infraspecific name
#'
#' Backbones disagree on how a rank marker is written. A notho- rank is stored
#' either in full or under its base rank ("nothosubsp." / "subsp."), and some
#' sources render a trinomial with no marker at all (GBIF's older builds;
#' zoological names always). Matching tries the cleaned name first, then these.
#'
#' @param cleaned Character vector from `clean_names()$cleaned`.
#' @return A list of three character vectors the length of `cleaned`: `folded`
#'   (notho- ranks under their base rank), `notho` (base ranks under their
#'   notho- form, for a hybrid written without it) and `bare` (every marker
#'   removed), each `NA` where it equals the cleaned name.
#' @noRd
infra_key_variants <- function(cleaned) {
  folded <- cleaned
  notho  <- cleaned
  for (mk in names(.infra_rank_base)) {
    base <- .infra_rank_base[[mk]]
    folded <- gsub(paste0(" ", mk, " "), paste0(" ", base, " "), folded,
                   fixed = TRUE)
    notho  <- gsub(paste0(" ", base, " "), paste0(" ", mk, " "), notho,
                   fixed = TRUE)
  }
  markers <- gsub(".", "\\.", unique(.infra_rank_canon), fixed = TRUE)
  bare <- gsub(paste0(" (", paste(markers, collapse = "|"), ")(?= )"), "",
               cleaned, perl = TRUE)
  same <- function(v) { v[!is.na(v) & v == cleaned] <- NA_character_; v }
  list(folded = same(folded), notho = same(notho), bare = same(bare))
}

#' Every ranked rendering of an infraspecific name
#'
#' The name's genus and two epithets with each infraspecific rank marker in
#' turn: "Pinus nigra laricio" and "Pinus nigra var. laricio" both give "Pinus
#' nigra subsp. laricio", "Pinus nigra f. laricio" and so on.
#'
#' @param cleaned Character vector from `clean_names()$cleaned`.
#' @return A data.frame with `idx`, the position in `cleaned`, and `name`. A
#'   name without exactly one infraspecific epithet has no rows.
#' @noRd
infra_rank_renderings <- function(cleaned) {
  bare <- infra_key_variants(cleaned)$bare
  bare <- ifelse(is.na(bare), cleaned, bare)
  idx  <- grep("^\\S+ [^ .]+ [^ .]+$", bare)
  markers <- unique(unname(.infra_rank_canon))
  binomial <- sub(" \\S+$", "", bare[idx])
  epithet  <- sub("^.* ", "", bare[idx])
  data.frame(
    idx  = rep(idx, times = length(markers)),
    name = paste(rep(binomial, times = length(markers)),
                 rep(markers, each = length(idx)),
                 rep(epithet, times = length(markers)),
                 recycle0 = TRUE),
    stringsAsFactors = FALSE
  )
}

# ---- Qualifier canonicalization (single source of truth) ----
#
# Every spelling of a qualifier maps to one canonical display token, used in
# the `qualifier` output column. The same table drives `qualifier_position`
# (genus vs species) and the internal aggregate concept flag that steers
# preserve-mode matching and the enrichment join. Keep all qualifier knowledge
# here so callers never re-derive the marker zoo.

# Compressed key (tolower, dots/spaces removed) -> canonical token.
.qualifier_canon_map <- c(
  cf      = "cf.",   aff   = "aff.",   nr = "nr.",
  agg     = "agg.",  aggr  = "agg.",
  sl      = "s.l.",  sstr  = "s.str.",
  sp      = "sp.",   spp   = "sp.",   spec = "sp.",   species = "sp.",
  sect    = "sect.",
  # infraspecific ranks; notho- and spelled-out variants fold to the base rank
  subsp   = "subsp.", subspecies = "subsp.", ssp = "subsp.", nssp = "subsp.",
  nothosubsp = "subsp.", nothossp = "subsp.",
  var     = "var.",  nothovar = "var.", nvar = "var.",
  subvar  = "subvar.", convar = "convar.",
  f       = "f.",    fo    = "f.",    forma = "f.",
  subf    = "subf.", subforma = "subf.",
  cv      = "cv.",   pv    = "pv.",
  # open nomenclature
  indet   = "indet.", nov  = "nov.",  gr = "group", group = "group",
  auct    = "auct.", sensu = "sensu", non = "non", nec = "nec", vel = "vel"
)

# Canonical tokens denoting an aggregate / sensu-lato concept.
.aggregate_tokens <- c("agg.", "s.l.")

# Canonical tokens after which the rest of a name is an informal designation
# (the number or letter of an undetermined species, a cultivar name) and never
# an author citation: "Rosa sp. 1", "Carex indet. A", "Malus domestica cv.
# Gala".
.designation_tokens <- c("sp.", "indet.", "cv.")
.designation_qualifier_pattern <- qualifier_word_pattern(
  names(.qualifier_canon_map)[.qualifier_canon_map %in% .designation_tokens])

# An undetermined-species marker written against its number ("sp1", "sp.2",
# "spec.3"): the marker, to be set apart from the number.
.glued_species_number_pattern <- "\\b(sp|spp|spec)\\.?(?=[0-9])"

# Multi-word and spaced concept markers, stripped before single-token parsing
# (the single-token pass would otherwise mangle "sensu lato" into "sensu", or
# split "f. sp." into a bare forma "f." plus a species "sp.").
# Order: s.str. before s.l. so "s. str." is never partly eaten by the s.l. rule.
# "nov. sp." / "n. sp." is "sp. nov." in the other word order: an undetermined
# species, recorded as "sp." like the forward form (whose "sp." comes first
# and is recorded by the single-token pass).
.concept_multiword <- list(
  list(pat = "\\s*\\b(sensu\\s+stricto|s\\.\\s*str(?:ict)?\\.?|s\\.\\s*s\\.?)(?=\\s|$)",
       canon = "s.str."),
  list(pat = "\\s*\\b(sensu\\s+lato|s\\.\\s*l(?:at)?\\.?|coll\\.(?:\\s*sp\\.?)?)(?=\\s|$)",
       canon = "s.l."),
  list(pat = "\\s*\\b(f\\.\\s*sp\\.?)(?=\\s|$)", canon = "f.sp."),
  list(pat = "\\s*\\b((?:nov\\.\\s*|nov\\s+|n\\.\\s*)sp(?:ec)?\\.?)(?=\\s|$)",
       canon = "sp.")
)

#' Canonicalize a raw qualifier token to its display form
#'
#' @param raw Character. A matched qualifier token (e.g. `"aggr."`, `"Cf"`).
#' @return The canonical token (e.g. `"agg."`, `"cf."`), or `raw` unchanged
#'   when it is not in the map.
#' @noRd
canon_qualifier <- function(raw) {
  if (is.na(raw)) return(NA_character_)
  key <- gsub("[. ]", "", tolower(raw))
  out <- unname(.qualifier_canon_map[key])
  if (is.na(out)) raw else out
}

# Trailing aggregate / sensu-lato marker on a *canonical name* (e.g. an
# accepted_name or an enrichment key). Used to line up aggregate join keys
# regardless of how each source spells the marker.
.agg_name_suffix <-
  "[ -](aggr?\\.?|s\\.\\s*l\\.?|sensu\\s+lato|coll\\.?(\\s*sp(ecies)?\\.?)?)$"

#' Strip a trailing aggregate marker from a canonical name
#'
#' @param x Character vector of canonical names.
#' @return `x` with any trailing aggregate marker removed (bare binomial).
#'   `NA` in, `NA` out.
#' @noRd
strip_agg_marker <- function(x) {
  sub(.agg_name_suffix, "", x, perl = TRUE, ignore.case = TRUE)
}

#' Canonicalize a trailing aggregate marker to `" aggr."`
#'
#' Folds the spelling variants (`agg`, `agg.`, `-agg`, `s.l.`, `sensu lato`,
#' `coll. sp.`) a name may carry to one form, so aggregate join keys line up
#' across backbones and enrichment sources. Names without a marker pass through.
#'
#' @param x Character vector of canonical names.
#' @return `x` with any aggregate marker normalized to `" aggr."`.
#' @noRd
canon_agg_marker <- function(x) {
  hit <- grepl(.agg_name_suffix, x, perl = TRUE, ignore.case = TRUE)
  hit[is.na(hit)] <- FALSE
  x[hit] <- paste0(strip_agg_marker(x[hit]), " aggr.")
  x
}

# Taxon ranks (uppercased) that denote a species aggregate but may carry the
# binomial without any marker in the name (e.g. COL's "SPECIES AGGREGATE").
.aggregate_rank_pattern <-
  "^(SPECIES AGGREGATE|AGGR\\.?|COLL\\.?\\s*SP(ECIES)?\\.?)$"

#' Test whether a canonical name carries an aggregate marker
#'
#' `TRUE` for names ending in any aggregate marker spelling (`agg.`, `aggr.`,
#' `-agg`, `s.l.`, `sensu lato`, `coll. sp.`). Exported for the taxifydb build
#' pipeline so it can keep aggregate source rows out of cross-backbone name
#' expansion (which would otherwise leak an aggregate trait onto the binomial
#' species key).
#'
#' @param x Character vector of canonical names.
#' @return Logical vector; `FALSE` for `NA`.
#' @keywords internal
#' @family Low-level building blocks
#' @examples
#' is_aggregate_name(c("Rubus fruticosus agg.", "Quercus robur", NA))
#'
#' @export
is_aggregate_name <- function(x) {
  !is.na(x) & strip_agg_marker(x) != x
}


#' Normalize aggregate markers on canonical names (build-time)
#'
#' Folds every aggregate marker a backbone or enrichment source may use to one
#' canonical form, `"<binomial> aggr."`, so taxify's matching engine and
#' enrichment join recognize aggregates uniformly regardless of source spelling.
#' Two cases are handled:
#' \itemize{
#'   \item a name already carrying a marker (`agg.`, `aggr.`, `-agg`, `s.l.`,
#'     `sensu lato`, `coll. sp.`) is rewritten to `"<binomial> aggr."`;
#'   \item a name at an aggregate \emph{rank} (`taxon_rank` such as
#'     `"SPECIES AGGREGATE"`, `"AGGR."`, `"COLL. SP."`) that carries no marker
#'     gets `" aggr."` appended.
#' }
#' Exported for the taxifydb build pipeline so the build and runtime sides share
#' one definition.
#'
#' @param name Character vector of canonical names.
#' @param rank Optional character vector of taxon ranks, the same length as
#'   `name`. When supplied, aggregate-rank rows without a marker are suffixed.
#' @return `name` with aggregate markers normalized to `" aggr."`.
#' @keywords internal
#' @family Low-level building blocks
#' @examples
#' normalize_aggregate_name(c("Rubus fruticosus agg.", "Quercus robur"))
#'
#' @export
normalize_aggregate_name <- function(name, rank = NULL) {
  out <- canon_agg_marker(name)
  if (!is.null(rank)) {
    rk <- toupper(trimws(rank))
    is_agg_rank <- !is.na(rk) & grepl(.aggregate_rank_pattern, rk)
    has_marker  <- grepl(.agg_name_suffix, out, perl = TRUE, ignore.case = TRUE)
    has_marker[is.na(has_marker)] <- FALSE
    need <- is_agg_rank & !has_marker & !is.na(out) & nzchar(out)
    out[need] <- paste0(out[need], " aggr.")
  }
  out
}


#' Clean a vector of taxonomic names (vectorized)
#'
#' All regex operations run on the full vector at once. Falls back to
#' per-element `detect_hybrid()` only for the small subset of names
#' that contain hybrid markers.
#'
#' @param x Character vector of taxonomic names.
#' @return A data.frame with columns: `original`, `cleaned` (rank markers kept,
#'   canonically spelled), `is_hybrid`, `qualifier` (canonical token),
#'   `qualifier_position` (`"genus"`/`"species"`), `infra_rank` (base rank of
#'   the lowest infraspecific marker, or `NA`), `is_aggregate` (internal concept
#'   flag), `genus_only`, `hybrid_name`, `genus_abbrev`, `authorship` (the
#'   author citation of the lowest-rank epithet, `NA` where the name carries
#'   none; see `split_name_authorship()`).
#' @noRd
clean_names <- function(x) {
  n <- length(x)
  s <- gsub(.lex_marks_class, " ", x, perl = TRUE)
  doubt <- doubt_position(s)
  s <- trimws(drop_doubt_marks(s))
  na_mask <- is.na(s) | !nzchar(s)

  # Normalize common mojibake
  s <- gsub("\u00c3\u0097", "\u00d7", s, fixed = TRUE)
  s <- gsub("\u00c3\u2014", "\u00d7", s, fixed = TRUE)

  # Strip a leading determination prefix (cf./aff.) -> genus-level qualifier,
  # recording the canonical token so it survives the strip. \\b guards real
  # genera like "Affinis".
  qualifier <- rep(NA_character_, n)
  qpos      <- rep(NA_character_, n)
  lead_pat  <- "^(cf|aff)\\b\\.?\\s+"
  lead_hit  <- grepl(lead_pat, s, perl = TRUE, ignore.case = TRUE)
  if (any(lead_hit)) {
    lm <- regexpr(lead_pat, s[lead_hit], perl = TRUE, ignore.case = TRUE)
    lead_tok <- sub("\\s+$", "", regmatches(s[lead_hit], lm))
    qualifier[lead_hit] <- vapply(lead_tok, canon_qualifier, character(1L),
                                  USE.NAMES = FALSE)
    qpos[lead_hit] <- "genus"
    s <- sub(lead_pat, "", s, perl = TRUE, ignore.case = TRUE)
  }

  # Detect hybrids \u2014 must be per-element due to tokenization logic.
  # Formula parents are parsed here only to build the full-formula lookup key
  # below; they are internal (not emitted as columns). Downstream trait code
  # re-derives them from `original` on demand.
  is_hybrid <- logical(n)
  hybrid_type <- rep(NA_character_, n)
  parent_1 <- rep(NA_character_, n)
  parent_2 <- rep(NA_character_, n)
  has_marker <- grepl(.hybrid_sign, s, fixed = TRUE) |
    grepl("(^|\\s)[xX](\\s|$)", s)
  if (any(has_marker & !na_mask)) {
    marker_idx <- which(has_marker & !na_mask)
    for (j in marker_idx) {
      h <- detect_hybrid(s[j])
      is_hybrid[j] <- h$is_hybrid
      hybrid_type[j] <- h$hybrid_type
      if (isTRUE(h$is_hybrid) && identical(h$hybrid_type, "formula")) {
        pf <- parse_hybrid_formula(s[j])
        parent_1[j] <- pf$parent_1
        parent_2[j] <- pf$parent_2
      }
      s[j] <- h$stripped
    }
  }

  s <- gsub(.glued_species_number_pattern, "\\1. ", s, perl = TRUE)

  # Multi-word / spaced concept markers (s.l., s.str., sensu lato/stricto),
  # marked first so the single-token pass never sees "sensu"/"lato" alone. The
  # first marker found is the one recorded; every occurrence is marked.
  for (mw in .concept_multiword) {
    mw_hit <- grepl(mw$pat, s, perl = TRUE, ignore.case = TRUE)
    mw_hit[is.na(mw_hit)] <- FALSE
    if (!any(mw_hit)) next
    mw_new <- mw_hit & is.na(qualifier)
    qualifier[mw_new] <- mw$canon
    qpos[mw_new]      <- "species"
    mw_mark <- if (mw$canon %in% .designation_tokens) .lex_designation
               else .lex_qualifier
    s[mw_hit] <- gsub(mw$pat, paste0(" ", mw_mark, " "), s[mw_hit],
                      perl = TRUE, ignore.case = TRUE)
  }

  # Single-token qualifiers: grepl locates matches, regexpr only on those strings.
  # Canonicalized to one display token per marker. Infraspecific ranks are not
  # qualifiers: they stay in the name for the authorship pass below.
  has_qual <- is.na(qualifier) & grepl(.nonrank_qualifier_pattern, s, perl = TRUE)
  if (any(has_qual)) {
    m_sub   <- regexpr(.nonrank_qualifier_pattern, s[has_qual], perl = TRUE)
    raw_tok <- regmatches(s[has_qual], m_sub)
    qualifier[has_qual] <- vapply(raw_tok, canon_qualifier, character(1L),
                                  USE.NAMES = FALSE)
    qpos[has_qual] <- "species"
  }

  # A question mark is recorded where no worded qualifier is: "Rosa sp.?" stays
  # an undetermined species, "Rubus fruticosus agg.?" an aggregate.
  doubted <- is.na(qualifier) & !is.na(doubt)
  qualifier[doubted] <- "?"
  qpos[doubted]      <- doubt[doubted]

  is_aggregate <- !is.na(qualifier) & qualifier %in% .aggregate_tokens

  # Mark the qualifiers and the parenthesized authors, then split the name
  # from its author citation in one token walk (never consumes the epithet;
  # keeps and canonicalizes the infraspecific rank markers).
  s <- gsub(.designation_qualifier_pattern, paste0(" ", .lex_designation, " "),
            s, perl = TRUE)
  s <- gsub(.nonrank_qualifier_pattern, paste0(" ", .lex_qualifier, " "), s,
            perl = TRUE)
  sa <- split_name_authorship(mark_paren_authors(s))
  s <- sa$name
  infra_rank <- sa$infra_rank
  authorship <- sa$authorship

  # Strip remaining brackets and numbers
  s <- gsub("\\([^)]*\\)", " ", s)
  s <- gsub("[0-9]+", " ", s)

  # Collapse whitespace
  s <- gsub("\\s+", " ", trimws(s))

  # Lowercase everything except genus (first token)
  genus_part <- sub(" .*", "", s)
  rest_part <- sub("^\\S+\\s*", "", s)
  has_rest <- nzchar(rest_part)
  s <- ifelse(has_rest, paste(genus_part, tolower(rest_part)), s)

  # Flag genus_only (count spaces instead of strsplit)
  word_count <- nchar(gsub("[^ ]", "", s)) + 1L
  word_count[na_mask] <- 0L
  genus_only <- !is.na(qualifier) &
    qualifier %in% c("sp.", "sect.", "agg.", "indet.") &
    word_count == 1L

  # Flag abbreviated genus (e.g. "Q. robur"): single-letter first token (with an
  # optional trailing period) and an epithet following. Hybrids excluded.
  abbrev_first <- sub(" .*", "", s)
  genus_abbrev <- !is_hybrid & word_count >= 2L &
    grepl("^[A-Za-z]\\.?$", abbrev_first)

  # Build the backbone display form of a hybrid name, which backbones store with
  # the multiplication sign retained: nothospecies as "Genus x epithet"
  # ("Quercus x hispanica") and nothogenus as "x Genus ..." ("x Cupressocyparis
  # leylandii"). Matching tries this alongside the sign-stripped `cleaned` form.
  hybrid_name <- rep(NA_character_, n)
  notho_mask <- is_hybrid & !is.na(hybrid_type) &
    hybrid_type == "nothospecies" & word_count >= 2L
  if (any(notho_mask)) {
    parts_list <- strsplit(s[notho_mask], " ", fixed = TRUE)
    hybrid_name[notho_mask] <- vapply(parts_list, function(p) {
      paste(p[1L], "\u00d7", paste(p[-1L], collapse = " "))
    }, character(1L))
  }
  ng_mask <- is_hybrid & !is.na(hybrid_type) &
    hybrid_type == "nothogenus" & word_count >= 1L & !is.na(s)
  if (any(ng_mask)) {
    hybrid_name[ng_mask] <- paste("\u00d7", s[ng_mask])
  }

  # For a formula, hybrid_name holds the full parent-expanded formula
  # ("Genus1 e1 \u00d7 Genus2 e2"), the form a backbone would store if it carries the
  # cross as a name. The matcher tries this first (Pass 1b); the cleaned name is
  # dropped so the truncating passes cannot re-collapse the cross to parent 1.
  formula_mask <- is_hybrid & !is.na(hybrid_type) & hybrid_type == "formula"
  fm <- formula_mask & !is.na(parent_1) & !is.na(parent_2)
  if (any(fm)) {
    hybrid_name[fm] <- paste(parent_1[fm], "\u00d7", parent_2[fm])
  }
  s[formula_mask] <- NA_character_

  # NA out the ones that were originally NA/empty
  s[na_mask] <- NA_character_
  is_hybrid[na_mask] <- FALSE
  qualifier[na_mask] <- NA_character_
  qpos[na_mask] <- NA_character_
  infra_rank[na_mask | formula_mask] <- NA_character_
  # A two-parent cross is not a single taxon and carries no one citation.
  authorship[na_mask | formula_mask] <- NA_character_
  is_aggregate[na_mask] <- FALSE
  genus_only[na_mask] <- FALSE
  hybrid_name[na_mask] <- NA_character_
  genus_abbrev[na_mask] <- FALSE

  data.frame(
    original           = x,
    cleaned            = s,
    is_hybrid          = is_hybrid,
    hybrid_type        = hybrid_type,
    qualifier          = qualifier,
    qualifier_position = qpos,
    infra_rank         = infra_rank,
    is_aggregate       = is_aggregate,
    genus_only         = genus_only,
    hybrid_name        = hybrid_name,
    genus_abbrev       = genus_abbrev,
    authorship         = authorship,
    stringsAsFactors   = FALSE
  )
}


#' Find the first qualifier in a name and its character position
#'
#' Handles two forms: an inline qualifier ("Pinus cf. sylvestris", caught by
#' `.qualifier_pattern`) and a leading genus-level "Cf." prefix
#' ("Cf. Pinus sylvestris"). The leading prefix is matched case-insensitively
#' and normalized to "cf.", mirroring the prefix strip in `clean_names()` so
#' the qualifier is recorded wherever the prefix is removed.
#'
#' @param name Character string (length 1).
#' @return A list with `qualifier` (character or NA) and `position` (integer
#'   character index, or NA).
#' @noRd
qualifier_match <- function(name) {
  if (length(name) != 1L || is.na(name)) {
    return(list(qualifier = NA_character_, position = NA_integer_))
  }
  # Leading genus-level "Cf." prefix, normalized to "cf."
  if (grepl("^[Cc][Ff]\\.?(?=\\s)", name, perl = TRUE)) {
    return(list(qualifier = "cf.", position = 1L))
  }
  m <- regexpr(.qualifier_pattern, name, perl = TRUE)
  if (m == -1L) return(list(qualifier = NA_character_, position = NA_integer_))
  list(qualifier = regmatches(name, m), position = as.integer(m))
}


#' Extract the first qualifier from a name
#'
#' @param name Character string.
#' @return The qualifier string (e.g., "cf.") or NA_character_.
#' @noRd
extract_qualifier <- function(name) {
  qualifier_match(name)$qualifier
}


#' Strip qualifiers from a name
#'
#' @param name Character string.
#' @return The name with qualifiers removed.
#' @noRd
strip_qualifier <- function(name) {
  gsub(.qualifier_pattern, " ", name, perl = TRUE)
}


# Accent / ligature character classes. Lowercase only \u2014 callers lowercase
# upstream. German umlauts (\u00e4/\u00f6/\u00fc) are handled separately via
# digraph transliteration (ae/oe/ue), so they're omitted from the bare-letter
# classes. Sources stored as \uXXXX escapes to keep the source ASCII.
# a-class (excl. \u00e4): a-grave, a-acute, a-circumflex, a-tilde, a-ring, a-macron
.accent_a <- "[\u00e0\u00e1\u00e2\u00e3\u00e5\u0101]"
# e-class: e-grave, e-acute, e-circumflex, e-diaeresis, e-macron
.accent_e <- "[\u00e8\u00e9\u00ea\u00eb\u0113]"
# i-class: i-grave, i-acute, i-circumflex, i-diaeresis, i-macron
.accent_i <- "[\u00ec\u00ed\u00ee\u00ef\u012b]"
# o-class (excl. \u00f6): o-grave/acute/circ/tilde, o-slash, o-macron
.accent_o <- "[\u00f2\u00f3\u00f4\u00f5\u00f8\u014d]"
# u-class (excl. \u00fc): u-grave, u-acute, u-circumflex, u-macron
.accent_u <- "[\u00f9\u00fa\u00fb\u016b]"
# y-class: y-acute, y-diaeresis
.accent_y <- "[\u00fd\u00ff]"
# d-class: eth (\u00f0), d-stroke (\u0111)
.accent_d <- "[\u00f0\u0111]"

#' Strip Latin-1 diacritics and common ligatures
#'
#' Maps accented letters to a canonical form for normalization keys. Most
#' diacritics collapse to the bare letter (e-acute -> e, n-tilde -> n).
#' German umlauts transliterate to digraphs (a-diaeresis -> ae, o-diaeresis
#' -> oe, u-diaeresis -> ue) so the umlauted and the digraph-spelled
#' variants of German-author species names (e.g. `boehmi`) fold to the same
#' key. Ligatures and special letters that don't decompose to a single base
#' letter expand similarly (ae-ligature -> ae, oe-ligature -> oe, sharp-s ->
#' ss, thorn -> th, l-stroke -> l).
#'
#' Operates on lowercased input; callers are responsible for lowercasing
#' upstream.
#'
#' @param x Character vector.
#' @return Character vector with accents/ligatures stripped.
#' @noRd
.strip_accents <- function(x) {
  # German umlauts first; digraph transliteration matches both the
  # umlauted and the de-umlauted spellings of German-author species names.
  x <- gsub("\u00e4", "ae", x, fixed = TRUE)  # a-diaeresis
  x <- gsub("\u00f6", "oe", x, fixed = TRUE)  # o-diaeresis
  x <- gsub("\u00fc", "ue", x, fixed = TRUE)  # u-diaeresis

  # Ligatures and special letters expanding to digraphs
  x <- gsub("\u00e6", "ae", x, fixed = TRUE)  # ae-ligature
  x <- gsub("\u0153", "oe", x, fixed = TRUE)  # oe-ligature
  x <- gsub("\u00df", "ss", x, fixed = TRUE)  # sharp-s
  x <- gsub("\u00fe", "th", x, fixed = TRUE)  # thorn

  # Bare-letter diacritics
  x <- gsub(.accent_a, "a", x, perl = TRUE)
  x <- gsub("\u00e7", "c", x, fixed = TRUE)   # c-cedilla
  x <- gsub(.accent_e, "e", x, perl = TRUE)
  x <- gsub(.accent_i, "i", x, perl = TRUE)
  x <- gsub("\u00f1", "n", x, fixed = TRUE)   # n-tilde
  x <- gsub(.accent_o, "o", x, perl = TRUE)
  x <- gsub(.accent_u, "u", x, perl = TRUE)
  x <- gsub(.accent_y, "y", x, perl = TRUE)
  x <- gsub(.accent_d, "d", x, perl = TRUE)
  x <- gsub("\u0142", "l", x, fixed = TRUE)   # l-stroke
  x
}


#' Vectorized Latin orthographic normalization
#'
#' Reduces common Latin spelling alternations to a canonical form so that
#' e.g. `hirtaeformis` and `hirtiformis` produce the same normalized key.
#' Applied identically to both query names and backbone names so the keys
#' line up on either side of the join.
#'
#' Pipeline:
#' 1. Lowercase.
#' 2. Strip Latin-1 diacritics and ligatures (e-acute to e, ae-ligature to
#'    ae, sharp-s to ss, etc.), applied to genus and epithet.
#' 3. Orthographic alternation on the epithet only: `ae`/`oe` -> `i`,
#'    trailing `ii` -> `i`, `y` -> `i`, `ph` -> `f`, `rh` -> `r`, `th` -> `t`.
#'
#' Step 2 runs before step 3, so ae-ligature -> `ae` -> `i` and oe-ligature
#' -> `oe` -> `i` fold into the same key as the de-ligatured forms.
#'
#' @param names Character vector of cleaned taxonomic names (genus + epithet).
#' @return Character vector of normalized forms.
#' @keywords internal
#' @family Low-level building blocks
#' @examples
#' taxify:::normalize_epithets(c("Pinus sylvestris", "Pinus silvestris", NA))
#'
#' @keywords internal
normalize_epithets <- function(names) {
  genus <- sub(" .*", "", names)
  rest  <- sub("^\\S+\\s*", "", names)
  has_rest <- nzchar(rest) & !is.na(rest)

  genus <- .strip_accents(tolower(genus))
  rest  <- latin_orthography(.strip_accents(tolower(rest)))

  result <- ifelse(has_rest, paste(genus, rest), genus)
  result[is.na(names)] <- NA_character_
  result
}


#' Fold the Latin orthographic alternations to one spelling
#'
#' `ae`/`oe` -> `i`, a word-final `ii` -> `i`, `y` -> `i`, `ph` -> `f`,
#' `rh` -> `r`, `th` -> `t`. The one definition behind both normalization
#' keys: [normalize_epithets()] applies it to a taxon name's epithets,
#' [normalize_syntaxon_name()] to every word of a syntaxon name.
#'
#' @param x Lowercased, accent-stripped character vector.
#' @return `x` with the alternations folded.
#' @noRd
latin_orthography <- function(x) {
  x <- gsub("ae|oe", "i", x)
  x <- gsub("ii\\b", "i", x, perl = TRUE)
  x <- chartr("y", "i", x)
  x <- gsub("ph", "f", x, fixed = TRUE)
  x <- gsub("rh", "r", x, fixed = TRUE)
  gsub("th", "t", x, fixed = TRUE)
}
