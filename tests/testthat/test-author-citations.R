# author_citations_agree(): the last concept test in pick_own_concept(). The
# pairs are citations of one name as two sources write it, taken from the
# wcvp asset against COL, WFO and GBIF.

test_that("citations of one name written differently agree", {
  same <- list(
    c("Greuter", "(Rech.f.) Greuter"),
    c("Chr.P.Sm. ex Link", "C.Sm. ex Link"),
    c("Ruiz & Pav. ex Wawra", "Wawra"),
    c("Rech.fil. & Schiman-Czeika", "Rech.f. & Schiman-Czeika"),
    c("(Sch.Bip. ex Klatt) R.K.Jansen, N.A.Harriman & Urbatsch",
      "(Klatt) R.K.Jansen, N.A.Harriman & Urbatsch"),
    c("D.Styles", "D.G.A.Styles"),
    c("(Bemth.) N.A.Wakef.", "(Benth.) N.A.Wakef."),
    c("A.St.-Hil.", "A.St.-Hil. & Moq."),
    c("Y.Wan & Chang C.Huang", "Y.Wan & C.C.Huang"),
    c("Vell.", "(Vell.) Triana"),
    c("Millsp.", "Millsp. ex Greenm."),
    c("(Blume ex C.Müll.) Kalkman", "(Blume ex Müll.Berol.) Kalkman"),
    c("Wall. ex A.DC.", "Wall. ex G.Don"),
    c("Mc Coy", "T.N.McCoy"),
    c("(Benth. ex A.DC.) A.Heller", "(Benth.) Jeps.")
  )
  for (p in same) {
    expect_true(author_citations_agree(p[1], p[2]), info = paste(p, collapse = " / "))
    expect_true(author_citations_agree(p[2], p[1]), info = paste(p, collapse = " / "))
  }
})

test_that("citations of different names do not agree", {
  different <- list(
    c("Michx.", "Hoppe & Hornsch. ex Bluff & Fingerh."),
    c("L.f.", "L."),
    c("L.", "Mill."),
    c("Rose", "Lowe"),
    c("(Lam.) Mez", "(Sw.) Mez"),
    c("Labill.", "Maiden, Blakely & Simmonds"),
    c("(Jord. & Fourr.) Baker", "(Haw.) Baker"),
    c("Costea & Stefanović", "Costea & M.A.R.Wright")
  )
  for (p in different) {
    expect_false(author_citations_agree(p[1], p[2]), info = paste(p, collapse = " / "))
  }
  expect_false(author_citations_agree(NA_character_, "L."))
})

test_that("the author of an upper- or Title-case binomial is not its epithet", {
  x <- c("PINUS ABIES L.", "Pinus Abies L.", "PINUS ABIES LOUR.",
         "QUERCUS ROBUR", "Quercus robur? L.")
  expect_equal(parse_authorship_vec(x), c("L.", "L.", "LOUR.", NA, "L."))

  p <- parse_name(x)
  expect_equal(p$specific_epithet,
               c("abies", "abies", "abies", "robur", "robur"))
  expect_equal(p$authorship, c("L.", "L.", "LOUR.", NA, "L."))
})

test_that("the author of an all-caps name resolves a homonym as the mixed-case one does", {
  x <- c("Pinus abies L.", "PINUS ABIES L.", "Pinus Abies L.",
         "Pinus abies Lour.", "PINUS ABIES LOUR.")
  r <- suppressWarnings(taxify(x, backbone = "wfo", verbose = FALSE))
  expect_equal(r$taxon_id,
               c("wfo-0000020", "wfo-0000020", "wfo-0000020",
                 "wfo-0000021", "wfo-0000021"))
  expect_equal(r$accepted_name,
               c(rep("Pinus sylvestris", 3L), rep("Cunninghamia lanceolata", 2L)))
})

test_that("the citation is that of the lowest-rank epithet", {
  x <- c("Poa annua L. subsp. exilis",
         "Poa annua L. subsp. exilis (Tomm.) Murb.",
         "Poa pratensis L. subsp. angustifolia (L.) Dumort.",
         "Poa annua L. var. reptans Hausskn.",
         "Rosa canina L. f. alba Mill.",
         "Poa annua L.",
         "PINUS ABIES VAR. ALBA MILL.")
  p <- parse_name(x)
  expect_equal(p$authorship,
               c(NA, "(Tomm.) Murb.", "(L.) Dumort.", "Hausskn.", "Mill.",
                 "L.", "MILL."))
  expect_equal(p$infrasp_epithet,
               c("exilis", "exilis", "angustifolia", "reptans", "alba", NA,
                 "alba"))
  expect_equal(parse_authorship_vec(x), p$authorship)
})

test_that("an informal designation is not a citation", {
  x <- c("Rosa sp. 1", "Rosa sp1", "Carex indet. A", "Carex nov. sp.",
         "Malus domestica cv. Gala", "Rosa sp. Kenya", "Quercus robur 2")
  p <- parse_name(x)
  expect_true(all(is.na(p$authorship)))
  # A cultivar marker is reported as the rank of the name, not as a qualifier.
  expect_equal(p$qualifier, c("sp.", "sp.", "indet.", "sp.", NA, "sp.", NA))
  expect_equal(p$infrasp_rank, c(rep(NA, 4L), "cv.", NA, NA))
  expect_equal(p$canonical,
               c("Rosa", "Rosa", "Carex", "Carex", "Malus domestica", "Rosa",
                 "Quercus robur"))
})

test_that("a citation keeps its initials, filius, connectives and brackets", {
  x <- c("Bembix carinata F. Smith, 1856",
         "Pinus sylvestris L. f.",
         "Psychotria penangensis Hook.f.",
         "Saxifraga angustifolia Haller f. ex Gaudin",
         "Bulla vesicaria (Lightfoot), 1786",
         "Phanera involucellata (Kurz) de Wit",
         "Tylosema (Schweinf.) Torre & Hillc.",
         "Picea abies (L.) H.Karst.",
         "Begonia andersonii hort.",
         "Quercus cf. robur L.",
         "Rubus fruticosus L. agg.")
  expect_equal(parse_name(x)$authorship,
               c("F. Smith, 1856", "L. f.", "Hook.f.", "Haller f. ex Gaudin",
                 "(Lightfoot), 1786", "(Kurz) de Wit",
                 "(Schweinf.) Torre & Hillc.", "(L.) H.Karst.", "hort.", "L.",
                 "L."))
})

test_that("a hybrid formula and an empty name carry no citation", {
  p <- parse_name(c("Salix alba L. \u00d7 Salix fragilis L.", NA, ""))
  expect_true(all(is.na(p$authorship)))
})

test_that("a genus is told from a Title-case binomial by what follows the author", {
  genus <- c("Rosa Linnaeus 1753", "Rosa Linnaeus, 1753", "Abatia Ruiz & Pav.",
             "Acaena Mutis ex L.", "Aaata de Laubenfels, 1930",
             "Aus van der Hoeven, 1850", "Aus De Broyer, 1984",
             "Abbotia McCook")
  p <- parse_name(genus)
  expect_equal(p$rank, rep("genus", 8L))
  expect_equal(p$authorship,
               c("Linnaeus 1753", "Linnaeus, 1753", "Ruiz & Pav.",
                 "Mutis ex L.", "de Laubenfels, 1930", "van der Hoeven, 1850",
                 "De Broyer, 1984", "McCook"))

  species <- parse_name(c("Quercus Robur", "Quercus Miller", "QUERCUS ROBUR",
                          "Quercus Robur Linnaeus, 1753", "Pinus Abies L.",
                          "Arctostaphylos Uva-Ursi"))
  expect_equal(species$rank, rep("species", 6L))
  expect_equal(species$authorship, c(NA, NA, NA, "Linnaeus, 1753", "L.", NA))
})
