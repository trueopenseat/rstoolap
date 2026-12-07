test_that("invalid SQL is reported with the engine's message", {
  con <- local_con()
  expect_error(dbGetQuery(con, "SELECT * FROM nosuchtable"), "nosuchtable")
  expect_error(dbGetQuery(con, "THIS IS NOT SQL"), "parse error")
})

test_that("a failed statement leaves the connection usable", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER PRIMARY KEY)")
  dbExecute(con, "INSERT INTO t VALUES (1)")
  expect_error(dbExecute(con, "INSERT INTO t VALUES (1)"))
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 1L)
})

test_that("a failure inside a transaction can be rolled back", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER PRIMARY KEY)")
  dbBegin(con)
  dbExecute(con, "INSERT INTO t VALUES (1)")
  expect_error(dbExecute(con, "INSERT INTO t VALUES (1)"))
  dbRollback(con)
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 0L)
})

test_that("each in-memory connection is private", {
  con1 <- dbConnect(Stoolap())
  con2 <- dbConnect(Stoolap())
  on.exit({
    dbDisconnect(con1)
    dbDisconnect(con2)
  })

  dbExecute(con1, "CREATE TABLE only_in_one (x INTEGER)")
  expect_true(dbExistsTable(con1, "only_in_one"))
  expect_false(dbExistsTable(con2, "only_in_one"))
})
