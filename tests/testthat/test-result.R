test_that("dbFetch walks a result in chunks", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  dbExecute(con, "INSERT INTO t VALUES (1), (2), (3), (4), (5)")

  res <- dbSendQuery(con, "SELECT x FROM t ORDER BY x")
  on.exit(dbClearResult(res))

  expect_true(dbIsValid(res))
  expect_identical(dbGetStatement(res), "SELECT x FROM t ORDER BY x")
  expect_identical(dbColumnInfo(res)$name, "x")
  expect_identical(dbColumnInfo(res)$type, "integer")
  expect_equal(dbGetRowCount(res), 0L)
  expect_false(dbHasCompleted(res))

  expect_equal(dbFetch(res, 2)$x, 1:2)
  expect_equal(dbGetRowCount(res), 2L)
  expect_false(dbHasCompleted(res))

  expect_equal(dbFetch(res, 2)$x, 3:4)
  expect_false(dbHasCompleted(res))

  expect_equal(dbFetch(res, 2)$x, 5L)
  expect_true(dbHasCompleted(res))
  expect_equal(dbGetRowCount(res), 5L)

  # Fetching past the end gives an empty frame with the same columns.
  tail <- dbFetch(res, 2)
  expect_identical(nrow(tail), 0L)
  expect_identical(names(tail), "x")
})

test_that("dbFetch with n = -1 returns everything that is left", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  dbExecute(con, "INSERT INTO t VALUES (1), (2), (3)")

  res <- dbSendQuery(con, "SELECT x FROM t ORDER BY x")
  on.exit(dbClearResult(res))
  expect_equal(dbFetch(res)$x, 1:3)
  expect_true(dbHasCompleted(res))

  res2 <- dbSendQuery(con, "SELECT x FROM t ORDER BY x")
  on.exit(dbClearResult(res2), add = TRUE)
  expect_equal(dbFetch(res2, 1)$x, 1L)
  expect_equal(dbFetch(res2)$x, 2:3)
})

test_that("a result with no rows keeps its columns", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER, y TEXT)")
  out <- dbGetQuery(con, "SELECT x, y FROM t")
  expect_identical(nrow(out), 0L)
  expect_identical(names(out), c("x", "y"))
})

test_that("dbClearResult releases the result", {
  con <- local_con()
  res <- dbSendQuery(con, "SELECT 1 AS one")
  expect_true(dbClearResult(res))
  expect_false(dbIsValid(res))
  expect_error(dbFetch(res), "cleared")
  expect_error(dbColumnInfo(res), "cleared")
  # Clearing twice is not an error.
  expect_true(dbClearResult(res))
})

test_that("a statement result reports affected rows and refuses fetching", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")

  res <- dbSendStatement(con, "INSERT INTO t VALUES (1), (2), (3)")
  on.exit(dbClearResult(res))
  expect_equal(dbGetRowsAffected(res), 3L)
  expect_error(dbFetch(res), "query result")

  info <- dbGetInfo(res)
  expect_identical(info$rows.affected, 3L)
  expect_false(info$is.query)
})

test_that("dbBind is refused with a useful message", {
  con <- local_con()
  res <- dbSendQuery(con, "SELECT 1 AS one")
  on.exit(dbClearResult(res))
  expect_error(dbBind(res, list(1)), "not supported")
})

test_that("dbGetQuery and dbExecute clear their result", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  expect_equal(dbExecute(con, "INSERT INTO t VALUES (1), (2)"), 2L)
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 2L)
})
