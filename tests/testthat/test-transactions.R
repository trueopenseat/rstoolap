test_that("a committed transaction is visible", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")

  expect_false(stoolap_in_transaction(con))
  dbBegin(con)
  expect_true(stoolap_in_transaction(con))
  dbExecute(con, "INSERT INTO t VALUES (1)")
  dbCommit(con)
  expect_false(stoolap_in_transaction(con))

  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 1L)
})

test_that("a rolled back transaction leaves nothing behind", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  dbExecute(con, "INSERT INTO t VALUES (1)")

  dbBegin(con)
  dbExecute(con, "INSERT INTO t VALUES (2)")
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 2L)
  dbRollback(con)

  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 1L)
})

test_that("dbWithTransaction commits on success", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")

  dbWithTransaction(con, {
    dbExecute(con, "INSERT INTO t VALUES (1)")
  })
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 1L)
  expect_false(stoolap_in_transaction(con))
})

test_that("dbWithTransaction rolls back on error", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")

  expect_error(
    dbWithTransaction(con, {
      dbExecute(con, "INSERT INTO t VALUES (1)")
      stop("boom")
    }),
    "boom"
  )
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 0L)
  expect_false(stoolap_in_transaction(con))
})

test_that("transaction mistakes are errors", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")

  expect_error(dbCommit(con), "no open transaction")
  expect_error(dbRollback(con), "no open transaction")

  dbBegin(con)
  expect_error(dbBegin(con), "already open")
  dbRollback(con)
})

test_that("snapshot isolation can be requested", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  dbBegin(con, isolation = "snapshot")
  dbExecute(con, "INSERT INTO t VALUES (1)")
  dbCommit(con)
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 1L)
})

test_that("a write inside a transaction uses the transaction", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1:3))
  dbBegin(con)
  dbAppendTable(con, "t", data.frame(x = 4:6))
  dbRollback(con)
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM t")$n, 3L)
})
