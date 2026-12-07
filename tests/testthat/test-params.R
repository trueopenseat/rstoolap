test_that("positional parameters are bound in order", {
  con <- local_con()
  out <- dbGetQuery(
    con,
    "SELECT ? AS a, ? AS b, ? AS c",
    params = list(1L, "x", TRUE)
  )
  expect_identical(out$a, 1L)
  expect_identical(out$b, "x")
  expect_true(out$c)
})

test_that("parameters work in a WHERE clause", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (id INTEGER, name TEXT)")
  dbExecute(con, "INSERT INTO t VALUES (1, 'a'), (2, 'b')")

  out <- dbGetQuery(con, "SELECT name FROM t WHERE id = ?", params = list(2L))
  expect_identical(out$name, "b")

  out2 <- dbGetQuery(
    con,
    "SELECT name FROM t WHERE id > ? AND name <> ?",
    params = list(1L, "b")
  )
  expect_identical(nrow(out2), 0L)
})

test_that("NA parameters become NULL", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT ? AS a", params = list(NA_integer_))
  expect_true(is.na(out$a))
  out2 <- dbGetQuery(con, "SELECT ? AS a", params = list(NA_character_))
  expect_true(is.na(out2$a))
})

test_that("a NULL parameter is accepted", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT ? AS a", params = list(NULL))
  expect_true(is.na(out$a))
})

test_that("R classes are converted before binding", {
  con <- local_con()
  out <- dbGetQuery(
    con,
    "SELECT ? AS f, ? AS d, ? AS t",
    params = list(factor("lvl"), as.Date("2024-01-02"),
                  as.POSIXct("2024-01-02 03:04:05", tz = "UTC"))
  )
  expect_identical(out$f, "lvl")
  expect_s3_class(out$d, "POSIXct")
  expect_equal(as.Date(out$d, tz = "UTC"), as.Date("2024-01-02"))
  expect_equal(out$t, as.POSIXct("2024-01-02 03:04:05", tz = "UTC"))
})

test_that("a string parameter with a quote is safe", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT ? AS s", params = list("it's"))
  expect_identical(out$s, "it's")
})

test_that("dbExecute takes parameters too", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t (id INTEGER, name TEXT)")
  expect_equal(
    dbExecute(con, "INSERT INTO t VALUES (?, ?)", params = list(1L, "a")),
    1L
  )
  expect_identical(dbGetQuery(con, "SELECT name FROM t")$name, "a")
})

test_that("a wrong number of parameters is an error", {
  con <- local_con()
  expect_error(dbGetQuery(con, "SELECT ? AS a"), "parameters")
  expect_error(
    dbGetQuery(con, "SELECT ? AS a", params = list(1L, 2L)),
    "parameters"
  )
})

test_that("unsupported parameters are refused", {
  con <- local_con()
  expect_error(
    dbGetQuery(con, "SELECT ? AS a", params = list(complex(1))),
    "unsupported parameter type"
  )
  expect_error(
    dbGetQuery(con, "SELECT ? AS a", params = list(1:2)),
    "length-one"
  )
  expect_error(
    dbGetQuery(con, "SELECT ? AS a", params = list(as.raw(1))),
    "binary"
  )
  expect_error(dbGetQuery(con, "SELECT 1", params = "nope"), "must be a list")
})

test_that("a VECTOR parameter is bound", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE v (emb VECTOR(3))")
  dbExecute(con, "INSERT INTO v VALUES (?)", params = list(list(c(1, 2, 3))))

  out <- dbGetQuery(con, "SELECT emb FROM v")
  expect_equal(out$emb[[1]], c(1, 2, 3))
})
