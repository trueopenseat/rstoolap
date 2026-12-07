test_that("a closed connection refuses work", {
  con <- dbConnect(Stoolap())
  dbDisconnect(con)
  expect_false(dbIsValid(con))
  expect_error(dbSendQuery(con, "SELECT 1"), "closed")
  expect_error(dbExecute(con, "CREATE TABLE t (x INTEGER)"), "closed")
  expect_error(dbListTables(con), "closed")
  # Disconnecting twice is not an error.
  expect_true(dbDisconnect(con))
})

test_that("table introspection works", {
  con <- local_con()
  expect_identical(dbListTables(con), character(0))
  expect_false(dbExistsTable(con, "t"))

  dbExecute(con, "CREATE TABLE t (id INTEGER, name TEXT, v FLOAT)")
  expect_identical(dbListTables(con), "t")
  expect_true(dbExistsTable(con, "t"))
  expect_true(dbExistsTable(con, "T"))
  expect_true(dbExistsTable(con, Id("t")))
  expect_false(dbExistsTable(con, "nope"))
  expect_identical(dbListFields(con, "t"), c("id", "name", "v"))
  expect_identical(dbListFields(con, Id("t")), c("id", "name", "v"))

  dbRemoveTable(con, "t")
  expect_false(dbExistsTable(con, "t"))
  expect_identical(dbListTables(con), character(0))
})

test_that("quoting produces standard SQL", {
  con <- local_con()
  expect_identical(as.character(dbQuoteIdentifier(con, "a")), '"a"')
  expect_identical(as.character(dbQuoteIdentifier(con, 'a"b')), '"a""b"')
  expect_identical(as.character(dbQuoteIdentifier(con, Id("s", "t"))), '"s"."t"')
  expect_identical(as.character(dbQuoteString(con, "a")), "'a'")
  expect_identical(as.character(dbQuoteString(con, "it's")), "'it''s'")
  expect_identical(as.character(dbQuoteString(con, NA_character_)), "NULL")

  expect_identical(as.character(dbQuoteLiteral(con, TRUE)), "TRUE")
  expect_identical(as.character(dbQuoteLiteral(con, NA)), "NULL")
  expect_identical(as.character(dbQuoteLiteral(con, 1L)), "1")
  expect_identical(as.character(dbQuoteLiteral(con, 1.5)), "1.5")
  expect_identical(as.character(dbQuoteLiteral(con, "a")), "'a'")
  expect_identical(as.character(dbQuoteLiteral(con, factor("a"))), "'a'")
  expect_identical(as.character(dbQuoteLiteral(con, NULL)), "NULL")
  expect_identical(
    as.character(dbQuoteLiteral(con, as.Date("2024-01-02"))),
    "'2024-01-02'"
  )
  expect_error(dbQuoteLiteral(con, as.raw(1)), "Cannot quote")
})

test_that("a quoted identifier round-trips through the engine", {
  con <- local_con()
  weird <- 'we"ird'
  dbExecute(con, paste0("CREATE TABLE ", dbQuoteIdentifier(con, weird), " (x INTEGER)"))
  expect_true(dbExistsTable(con, weird))
  dbExecute(con, paste0("INSERT INTO ", dbQuoteIdentifier(con, weird), " VALUES (1)"))
  out <- dbGetQuery(con, paste0("SELECT x FROM ", dbQuoteIdentifier(con, weird)))
  expect_equal(out$x, 1L)
})
