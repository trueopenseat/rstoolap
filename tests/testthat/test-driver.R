test_that("the driver is valid and reports itself", {
  drv <- Stoolap()
  expect_s4_class(drv, "StoolapDriver")
  expect_true(dbIsValid(drv))
  expect_true(dbUnloadDriver(drv))
  expect_identical(dbListConnections(drv), list())

  info <- dbGetInfo(drv)
  expect_identical(info$driver, "Stoolap")
  expect_match(info$db.version, "^[0-9]+\\.[0-9]+")
})

test_that("an in-memory connection works and is independent", {
  con1 <- dbConnect(Stoolap())
  con2 <- dbConnect(Stoolap())
  on.exit({
    dbDisconnect(con1)
    dbDisconnect(con2)
  })

  expect_true(dbIsValid(con1))
  dbExecute(con1, "CREATE TABLE t (x INTEGER)")
  expect_false(dbExistsTable(con2, "t"))

  info <- dbGetInfo(con1)
  expect_identical(info$dbname, ":memory:")
  expect_identical(info$dsn, "memory://")
  expect_false(info$in.transaction)
})

test_that("a file connection persists and can be reopened", {
  path <- tempfile(fileext = ".db")
  on.exit(unlink(path, recursive = TRUE), add = TRUE)

  con <- dbConnect(Stoolap(), path)
  dbExecute(con, "CREATE TABLE t (x INTEGER)")
  dbExecute(con, "INSERT INTO t VALUES (1), (2)")
  dbDisconnect(con)
  expect_false(dbIsValid(con))

  con2 <- dbConnect(Stoolap(), path)
  on.exit(dbDisconnect(con2), add = TRUE)
  expect_equal(dbGetQuery(con2, "SELECT SUM(x) AS s FROM t")$s, 3L)
})

test_that("a file DSN with options is passed through", {
  path <- tempfile(fileext = ".db")
  on.exit(unlink(path, recursive = TRUE), add = TRUE)
  con <- dbConnect(Stoolap(), path, sync_mode = "full", compression = "on")
  on.exit(dbDisconnect(con), add = TRUE)
  expect_match(dbGetInfo(con)$dsn, "sync_mode=full", fixed = TRUE)
  expect_match(dbGetInfo(con)$dsn, "compression=on", fixed = TRUE)
  expect_equal(dbGetQuery(con, "SELECT 1 AS one")$one, 1L)
})

test_that("a file path becomes a DSN the engine can open", {
  path <- tempfile(fileext = ".db")
  on.exit(unlink(path, recursive = TRUE), add = TRUE)
  # Taken before the connection: once the engine has created the directory,
  # normalizePath() also resolves symlinks, as on macOS.
  expected <- normalizePath(path, mustWork = FALSE, winslash = "/")

  con <- dbConnect(Stoolap(), path)
  on.exit(dbDisconnect(con), add = TRUE)

  # Everything after "file://" is the path the engine opens, so a Windows
  # drive letter must not be preceded by a slash.
  dsn <- dbGetInfo(con)$dsn
  expect_true(startsWith(dsn, "file://"))
  expect_identical(substring(dsn, 8L), expected)
})

test_that("dbDataType maps R types to Stoolap types", {
  drv <- Stoolap()
  expect_identical(dbDataType(drv, TRUE), "BOOLEAN")
  expect_identical(dbDataType(drv, 1L), "INTEGER")
  expect_identical(dbDataType(drv, 1.5), "FLOAT")
  expect_identical(dbDataType(drv, "a"), "TEXT")
  expect_identical(dbDataType(drv, factor("a")), "TEXT")
  expect_identical(dbDataType(drv, Sys.Date()), "TIMESTAMP")
  expect_identical(dbDataType(drv, Sys.time()), "TIMESTAMP")
  expect_identical(dbDataType(drv, list(c(1, 2))), "VECTOR")
  expect_error(dbDataType(drv, as.raw(1)), "binary")
  expect_error(dbDataType(drv, complex(1)), "Unsupported")

  types <- dbDataType(drv, data.frame(a = 1L, b = "x"))
  expect_identical(unname(types), c("INTEGER", "TEXT"))
})

test_that("dbConnect rejects a bad dbname", {
  expect_error(dbConnect(Stoolap(), c("a", "b")), "single string")
  expect_error(dbConnect(Stoolap(), NA_character_), "single string")
})
