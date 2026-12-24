test_that("clean_names strips trailing authorship", {
  res <- clean_names("Quercus robur L.")
  expect_equal(res$cleaned, "Quercus robur")
  expect_false(res$is_hybrid)
  expect_true(is.na(res$qualifier))
})

test_that("clean_names strips parenthesized authorship", {
  res <- clean_names("Rosa canina var. dumalis (Bechst.) Baker")
  # var. is kept as part of the name, (Bechst.) stripped as paren author, Baker
  # as trailing
  expect_equal(res$cleaned, "Rosa canina var. dumalis")
  expect_equal(res$infra_rank, "var.")
  expect_true(is.na(res$qualifier))
})

test_that("clean_names strips qualifiers", {
  res <- clean_names("Pinus cf. sylvestris")
  expect_equal(res$cleaned, "Pinus sylvestris")
  expect_equal(res$qualifier, "cf.")

  res2 <- clean_names("Festuca aff. rubra")
  expect_equal(res2$cleaned, "Festuca rubra")
  expect_equal(res2$qualifier, "aff.")
})

test_that("clean_names strips s.l. and s.str. qualifiers", {
  res <- clean_names("Ranunculus auricomus s.l.")
  expect_equal(res$cleaned, "Ranunculus auricomus")
  expect_equal(res$qualifier, "s.l.")

  res2 <- clean_names("Ranunculus auricomus s.str.")
  expect_equal(res2$cleaned, "Ranunculus auricomus")
  expect_equal(res2$qualifier, "s.str.")
})

test_that("clean_names normalizes ssp./nssp. infra-rank markers to subsp.", {
  res <- clean_names("Pinus mugo ssp. uncinata")
  expect_equal(res$cleaned, "Pinus mugo subsp. uncinata")
  expect_equal(res$infra_rank, "subsp.")
  expect_true(is.na(res$qualifier))

  res2 <- clean_names("Festuca ovina nssp. hirtula")
  expect_equal(res2$cleaned, "Festuca ovina nothosubsp. hirtula")
  expect_equal(res2$infra_rank, "subsp.")

  # the fully spelled marker is untouched
  expect_equal(clean_names("Pinus mugo subsp. uncinata")$cleaned,
               "Pinus mugo subsp. uncinata")

  # ssp is only a marker as a whole bounded token, not inside a genus/epithet
  expect_true(is.na(clean_names("Sspiraea alba")$infra_rank))
})

test_that("clean_names normalizes ssp./nssp. across a vector", {
  df <- clean_names(c("Pinus mugo ssp. uncinata", "Festuca ovina nssp. hirtula",
                      "Quercus robur"))
  expect_equal(df$infra_rank, c("subsp.", "subsp.", NA))
  expect_equal(df$cleaned,
               c("Pinus mugo subsp. uncinata", "Festuca ovina nothosubsp. hirtula",
                 "Quercus robur"))
})

test_that("clean_names recognizes s.s. as sensu stricto (s.str.)", {
  res <- clean_names("Quercus robur s.s.")
  expect_equal(res$cleaned, "Quercus robur")
  expect_equal(res$qualifier, "s.str.")
  expect_false(res$is_aggregate)

  # spaced form too
  expect_equal(clean_names("Quercus robur s. s.")$qualifier, "s.str.")

  # s.str. and sensu stricto still resolve to the same token
  expect_equal(clean_names("Quercus robur s.str.")$qualifier, "s.str.")

  df <- clean_names(c("Quercus robur s.s.", "Quercus robur s.l."))
  expect_equal(df$qualifier, c("s.str.", "s.l."))
  expect_equal(df$is_aggregate, c(FALSE, TRUE))
})

test_that("infraspecific rank variants fold to their base rank token", {
  rk <- function(x) clean_names(x)$infra_rank
  # forma spellings
  expect_equal(rk("Carex flacca fo. serrulata"), "f.")
  expect_equal(clean_names("Carex flacca forma serrulata")$cleaned,
               "Carex flacca f. serrulata")
  # additional ICN infraspecific ranks
  expect_equal(rk("Carex flacca subvar. serrulata"), "subvar.")
  expect_equal(rk("Carex flacca subf. serrulata"), "subf.")
  expect_equal(rk("Carex flacca convar. serrulata"), "convar.")
  # notho- (hybrid) ranks report the base rank; the name keeps the notho- form
  res <- clean_names("Carex flacca nothosubsp. serrulata")
  expect_equal(res$cleaned, "Carex flacca nothosubsp. serrulata")
  expect_equal(res$infra_rank, "subsp.")
  expect_equal(rk("Carex flacca nothovar. serrulata"), "var.")
  # spelled-out subspecies
  expect_equal(rk("Carex flacca subspecies serrulata"), "subsp.")
})

test_that("cultivar and pathogen infrasubspecific markers are recognized", {
  expect_equal(clean_names("Malus domestica cv. Gala")$cleaned, "Malus domestica")
  expect_equal(clean_names("Malus domestica cv. Gala")$qualifier, "cv.")
  # forma specialis is one concept, not a bare forma + species
  res <- clean_names("Fusarium oxysporum f. sp. lycopersici")
  expect_equal(res$cleaned, "Fusarium oxysporum lycopersici")
  expect_equal(res$qualifier, "f.sp.")
  expect_equal(clean_names("Xanthomonas campestris pv. campestris")$qualifier, "pv.")
})

test_that("open-nomenclature and determination markers are recognized", {
  expect_equal(clean_names("Carex nr. flacca")$cleaned, "Carex flacca")
  expect_equal(clean_names("Carex nr. flacca")$qualifier, "nr.")

  # indeterminate reduces to a genus-level concept
  res <- clean_names("Carex indet.")
  expect_equal(res$cleaned, "Carex")
  expect_equal(res$qualifier, "indet.")
  expect_true(res$genus_only)

  # sp. nov.: the "nov." marker is stripped, sp. recorded
  expect_equal(clean_names("Carex sp. nov.")$cleaned, "Carex")
  expect_equal(clean_names("Carex sp. nov.")$qualifier, "sp.")
})

test_that("long/bare concept variants map like their short forms", {
  expect_equal(clean_names("Quercus robur s. lat.")$qualifier, "s.l.")   # long s.l.
  expect_equal(clean_names("Rubus fruticosus coll.")$qualifier, "s.l.")  # bare coll.
  expect_true(clean_names("Rubus fruticosus coll.")$is_aggregate)
})

test_that("species-group markers are recognized", {
  expect_equal(clean_names("Anopheles gambiae group")$cleaned, "Anopheles gambiae")
  expect_equal(clean_names("Anopheles gambiae group")$qualifier, "group")
  expect_equal(clean_names("Anopheles gambiae gr.")$qualifier, "group")
})

test_that("added markers do not match inside a real epithet", {
  # the (?=\\s|$) anchor keeps tokens from matching mid-word
  expect_true(is.na(clean_names("Carex novae-zelandiae")$qualifier))
  expect_true(is.na(clean_names("Carex gracilis")$qualifier))
  expect_true(is.na(clean_names("Convallaria majalis")$qualifier))
  expect_equal(clean_names("Carex novae-zelandiae")$cleaned, "Carex novae-zelandiae")
})

test_that("clean_names strips agg. qualifier", {
  res <- clean_names("Rubus fruticosus agg.")
  expect_equal(res$cleaned, "Rubus fruticosus")
  expect_equal(res$qualifier, "agg.")
})

test_that("clean_names records a stripped leading Cf. prefix as a qualifier", {
  res <- clean_names("Cf. Pinus sylvestris")
  expect_equal(res$cleaned, "Pinus sylvestris")
  expect_equal(res$qualifier, "cf.")

  # lowercase and no-period leading forms too
  expect_equal(clean_names("cf. Pinus sylvestris")$qualifier, "cf.")
  expect_equal(clean_names("Cf Pinus sylvestris")$qualifier, "cf.")
})

test_that("clean_names records a stripped leading Cf. prefix as a qualifier", {
  df <- clean_names(c("Cf. Pinus sylvestris", "Quercus robur"))
  expect_equal(df$qualifier[1L], "cf.")
  expect_equal(df$cleaned[1L], "Pinus sylvestris")
  expect_true(is.na(df$qualifier[2L]))
})

test_that("qualifier is canonicalized across spellings", {
  expect_equal(clean_names("Rubus fruticosus aggr.")$qualifier, "agg.")
  expect_equal(clean_names("Rubus fruticosus agg")$qualifier, "agg.")
  expect_equal(clean_names("Taraxacum officinale sensu lato")$qualifier, "s.l.")
  expect_equal(clean_names("Taraxacum officinale s. l.")$qualifier, "s.l.")
  expect_equal(clean_names("Ranunculus auricomus sensu stricto")$qualifier, "s.str.")
  expect_equal(clean_names("Taraxacum officinale sensu lato")$cleaned,
               "Taraxacum officinale")
})

test_that("qualifier_position distinguishes genus vs species placement", {
  expect_equal(clean_names("Cf. Pinus sylvestris")$qualifier_position, "genus")
  expect_equal(clean_names("Pinus cf. sylvestris")$qualifier_position, "species")
  expect_equal(clean_names("Rubus fruticosus agg.")$qualifier_position, "species")
  expect_true(is.na(clean_names("Quercus robur")$qualifier_position))

  df <- clean_names(c("Cf. Pinus sylvestris", "Pinus cf. sylvestris",
                      "Quercus robur"))
  expect_equal(df$qualifier_position, c("genus", "species", NA))
})

test_that("is_aggregate flags aggregate and sensu-lato concepts only", {
  expect_true(clean_names("Rubus fruticosus agg.")$is_aggregate)
  expect_true(clean_names("Taraxacum officinale s.l.")$is_aggregate)
  expect_false(clean_names("Pinus cf. sylvestris")$is_aggregate)
  expect_false(clean_names("Ranunculus auricomus s.str.")$is_aggregate)
  expect_false(clean_names("Quercus robur")$is_aggregate)

  df <- clean_names(c("Rubus fruticosus agg.", "Pinus cf. sylvestris"))
  expect_equal(df$is_aggregate, c(TRUE, FALSE))
})

test_that("clean_names lowercases epithet but keeps genus", {
  res <- clean_names("QUERCUS ROBUR")
  expect_equal(res$cleaned, "QUERCUS robur")
})

test_that("clean_names handles NA and empty strings", {
  res <- clean_names(NA_character_)
  expect_true(is.na(res$cleaned))

  res2 <- clean_names("")
  expect_true(is.na(res2$cleaned))

  res3 <- clean_names("   ")
  expect_true(is.na(res3$cleaned))
})

test_that("clean_names strips brackets and numbers", {
  res <- clean_names("Quercus robur (123)")
  expect_equal(res$cleaned, "Quercus robur")
})

test_that("clean_names collapses whitespace", {
  res <- clean_names("Quercus   robur")
  expect_equal(res$cleaned, "Quercus robur")
})

test_that("clean_names returns correct data.frame", {
  nms <- c("Quercus robur L.", "Pinus cf. sylvestris", NA)
  df <- clean_names(nms)
  expect_s3_class(df, "data.frame")
  expect_equal(nrow(df), 3L)
  expect_named(df, c("original", "cleaned", "is_hybrid", "hybrid_type",
                     "qualifier", "qualifier_position", "infra_rank",
                     "is_aggregate",
                     "genus_only", "hybrid_name", "genus_abbrev",
                     "authorship"))
  expect_equal(df$original, nms)
  expect_equal(df$cleaned[1L], "Quercus robur")
  expect_equal(df$qualifier[2L], "cf.")
  expect_true(is.na(df$cleaned[3L]))
})

test_that("clean_names detects hybrid and strips marker", {
  res <- clean_names("Quercus \u00d7 hispanica")
  expect_true(res$is_hybrid)
  expect_equal(res$cleaned, "Quercus hispanica")
})

test_that("clean_names handles complex authorship chains", {
  res <- clean_names("Festuca rubra L. ex Huds.")
  expect_equal(res$cleaned, "Festuca rubra")
})


# -- normalize_epithets: accent + ligature + orthographic alternation --

test_that("normalize_epithets folds ligatures and digraph variants", {
  # ae-ligature and ae-digraph collapse to the same key
  expect_identical(
    taxify:::normalize_epithets("Quercus \u00e6gypticus"),
    taxify:::normalize_epithets("Quercus aegypticus")
  )
  # oe-ligature and oe-digraph collapse to the same key
  expect_identical(
    taxify:::normalize_epithets("Genus p\u0153cilia"),
    taxify:::normalize_epithets("Genus poecilia")
  )
})

test_that("normalize_epithets folds German umlauts to digraphs", {
  # Umlauted and de-umlauted German spellings of author names match
  expect_identical(
    taxify:::normalize_epithets("Carex b\u00f6hmii"),
    taxify:::normalize_epithets("Carex boehmii")
  )
  expect_identical(
    taxify:::normalize_epithets("Hieracium m\u00fcllerianum"),
    taxify:::normalize_epithets("Hieracium muellerianum")
  )
})

test_that("normalize_epithets strips other Latin-1 diacritics", {
  expect_identical(
    taxify:::normalize_epithets("Genus l\u00e9ve\u00edllei"),
    taxify:::normalize_epithets("Genus leveillei")
  )
  expect_identical(
    taxify:::normalize_epithets("Genus n\u00fa\u00f1ezii"),
    taxify:::normalize_epithets("Genus nunezii")
  )
})

test_that("normalize_epithets still applies orthographic alternation", {
  # ae -> i collapses hirtaeformis and hirtiformis
  expect_identical(
    taxify:::normalize_epithets("Quercus hirtaeformis"),
    taxify:::normalize_epithets("Quercus hirtiformis")
  )
  # y -> i, ph -> f, th -> t
  expect_equal(taxify:::normalize_epithets("Genus phyllothalamus"),
               "genus fillotalamus")
})

test_that("normalize_epithets handles NA, empty, and single-word input", {
  expect_true(is.na(taxify:::normalize_epithets(NA_character_)))
  expect_equal(taxify:::normalize_epithets(""), "")
  expect_equal(taxify:::normalize_epithets("Festulolium"), "festulolium")
})

# ---- Title-Case / all-caps epithets vs authorship (#8) ----

test_that("clean_names() keeps a Title-Case specific epithet (#8)", {
  expect_equal(clean_names("Quercus Robur")$cleaned, "Quercus robur")
  expect_equal(clean_names("Panthera Leo")$cleaned, "Panthera leo")
  # A trailing real author is still removed off a Title-Case epithet.
  expect_equal(clean_names("Quercus Robur L.")$cleaned, "Quercus robur")
})

test_that("clean_names() keeps an all-caps legacy epithet (#8)", {
  # An author-less all-caps binomial must not lose its epithet; the genus keeps
  # its case (matching folds case) but the epithet survives, lowercased.
  expect_equal(clean_names("QUERCUS ROBUR")$cleaned, "QUERCUS robur")
  expect_equal(clean_names("ROSA CANINA DUMALIS")$cleaned, "ROSA canina dumalis")
})

test_that("clean_names() reduces a genus-plus-author to the bare genus (#8)", {
  expect_equal(clean_names("Rosa L.")$cleaned, "Rosa")
})

test_that("clean_names() strips internal-capital author abbreviations (#8)", {
  cases <- c("Picea abies (L.) H.Karst.", "Acer pseudoplatanus DC.",
             "Solidago canadensis A.Gray", "Fagus sylvatica J.Presl",
             "Erica carnea McClint.")
  expected <- c("Picea abies", "Acer pseudoplatanus", "Solidago canadensis",
                "Fagus sylvatica", "Erica carnea")
  expect_equal(clean_names(cases)$cleaned, expected)
})

test_that("clean_names() keeps a lowercase infraspecific epithet, drops author (#8)", {
  # dumalis (lowercase infra epithet) stays; Baker (trailing author) goes.
  expect_equal(clean_names("Rosa canina dumalis Baker")$cleaned,
               "Rosa canina dumalis")
})

test_that("clean_names() drops a doubt question mark and keeps the epithet", {
  cases <- c("Quercus robur?", "Quercus ?robur", "Quercus robur ? L.")
  expect_equal(clean_names(cases)$cleaned, rep("Quercus robur", 3L))
  # A lone question mark is an empty name.
  expect_true(is.na(clean_names("?")$cleaned))
  # Inside a word it stands for a lost character and does not split the word.
  expect_equal(clean_names("Sch?nus nigricans")$cleaned, "Sch?nus nigricans")
  expect_equal(clean_names("Sch?nus nigricans?")$cleaned, "Sch?nus nigricans")

  r <- taxify("Quercus robur?", backbone = "wfo", verbose = FALSE)
  expect_equal(r$matched_name, "Quercus robur")
  expect_equal(r$rank, "species")
})

test_that("clean_names() reads an undetermined species in every word order", {
  cases <- c("Carex nov. sp.", "Carex n. sp.", "Carex sp. nov.", "Carex nov sp",
             "Rosa sp. 1", "Rosa sp1", "Rosa sp.2", "Rosa spec. 3",
             "Hieracium spec.", "Carex indet. A", "Rosa sp. Kenya")
  cl <- clean_names(cases)
  expect_equal(cl$cleaned, sub(" .*", "", cases))
  expect_equal(cl$qualifier, c(rep("sp.", 9L), "indet.", "sp."))
  expect_true(all(cl$genus_only))
  expect_true(all(is.na(cl$authorship)))

  # After a species the marker is recorded and the binomial stays.
  cl <- clean_names(c("Carex flava sp. nov.", "Malus domestica cv. Gala"))
  expect_equal(cl$cleaned, c("Carex flava", "Malus domestica"))
  expect_equal(cl$qualifier, c("sp.", "cv."))
  expect_false(any(cl$genus_only))
})

test_that("clean_names() drops the citation between an author's filius and ex", {
  cl <- clean_names(c("Saxifraga angustifolia Haller f. ex Gaudin",
                      "Poa \u00d7 coarctata Haller f. ex Gaudin",
                      "Rosa canina L. f. alba Mill."))
  expect_equal(cl$cleaned,
               c("Saxifraga angustifolia", "Poa coarctata", "Rosa canina f. alba"))
  expect_equal(cl$infra_rank, c(NA, NA, "f."))
  expect_equal(cl$hybrid_name[2L], "Poa \u00d7 coarctata")
})

test_that("clean_names() ends the name at a parenthesized author", {
  cl <- clean_names(c("Phanera cardiophylla (Merr.) de Wit",
                      "Tsuga (Endl.) Carri\u00e8re",
                      "Bombus (Pyrobombus) pratorum",
                      "Piper excelsum subsp. psittacorum (Endl.) de Lange"))
  expect_equal(cl$cleaned,
               c("Phanera cardiophylla", "Tsuga", "Bombus pratorum",
                 "Piper excelsum subsp. psittacorum"))
})

test_that("clean_names() reads the rank markers of an all-caps name", {
  cl <- clean_names(c("PINUS ABIES VAR. ALBA MILL.", "QUERCUS X HISPANICA LAM."))
  expect_equal(tolower(cl$cleaned), c("pinus abies var. alba", "quercus hispanica"))
  expect_equal(cl$infra_rank, c("var.", NA))
  expect_equal(cl$is_hybrid, c(FALSE, TRUE))
  expect_equal(cl$hybrid_type[2L], "nothospecies")
})

test_that("a bare genus or binomial passes through the token walk unchanged", {
  x <- c("Quercus", "Quercus robur", "QUERCUS ROBUR", "Quercus Robur", NA, "",
         "Q. robur")
  expect_equal(clean_names(x)$cleaned,
               c("Quercus", "Quercus robur", "QUERCUS robur", "Quercus robur",
                 NA, NA, "Q. robur"))
  expect_true(all(is.na(clean_names(x)$authorship)))
})

test_that("an epithet with a character lost in transcoding stays the epithet", {
  cl <- clean_names(c("Quercus r?bur", "Quercus r?bur L.", "Quercus r\ufffdbur",
                      "Quercus robur? L.", "Rosa canina M?ller"))
  expect_equal(cl$cleaned, c("Quercus r?bur", "Quercus r?bur",
                             "Quercus r\ufffdbur", "Quercus robur",
                             "Rosa canina"))
  expect_equal(cl$authorship, c(NA, "L.", NA, "L.", "M?ller"))

  r <- taxify("Quercus r?bur", backbone = "wfo", verbose = FALSE)
  expect_equal(r$matched_name, "Quercus robur")
  expect_equal(r$match_type, "fuzzy")
})

test_that("a doubt question mark is recorded as a qualifier", {
  x <- c("Quercus robur?", "Quercus ?robur", "Quercus ? robur L.",
         "?Quercus robur", "Quercus? robur", "x Cupressocyparis? leylandii",
         "Quercus?", "Quercus r?bur", "Quercus robur", "?", NA)
  cl <- clean_names(x)
  expect_equal(cl$qualifier, c(rep("?", 7L), rep(NA, 4L)))
  expect_equal(cl$qualifier_position,
               c(rep("species", 3L), rep("genus", 4L), rep(NA, 4L)))
  expect_equal(cl$cleaned[c(1:5, 7L)],
               c(rep("Quercus robur", 5L), "Quercus"))
  expect_false(any(cl$is_aggregate | cl$genus_only))

  # A worded qualifier carries the matching behaviour and is kept.
  worded <- clean_names(c("Rosa sp.?", "Rubus fruticosus agg.?",
                          "Quercus cf. robur?", "? cf. Quercus robur"))
  expect_equal(worded$qualifier, c("sp.", "agg.", "cf.", "cf."))
  expect_equal(worded$genus_only, c(TRUE, FALSE, FALSE, FALSE))

  expect_equal(parse_name("Quercus robur?")$qualifier, "?")
  r <- taxify("Quercus robur?", backbone = "wfo", verbose = FALSE)
  expect_equal(r$qualifier, "?")
  expect_equal(r$match_type, "exact")
})
