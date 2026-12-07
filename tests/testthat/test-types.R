test_that("scalar types round-trip", {
  con <- local_con()
  df <- test_frame()
  dbWriteTable(con, "t", df)
  out <- dbReadTable(con, "t")

  expect_identical(names(out), names(df))
  expect_identical(out$i, df$i)
  expect_identical(out$d, df$d)
  expect_identical(out$s, df$s)
  expect_identical(out$l, df$l)
})

test_that("a timestamp column comes back as POSIXct in UTC", {
  con <- local_con()
  when <- as.POSIXct(c("2024-01-02 03:04:05", "2024-06-07 08:09:10"), tz = "UTC")
  dbWriteTable(con, "t", data.frame(when = when))

  out <- dbReadTable(con, "t")
  expect_s3_class(out$when, "POSIXct")
  expect_identical(attr(out$when, "tzone"), "UTC")
  expect_equal(out$when, when)
})

test_that("a Date column is stored as a timestamp", {
  con <- local_con()
  days <- as.Date(c("2024-01-02", "2024-06-07"))
  dbWriteTable(con, "t", data.frame(d = days))

  out <- dbReadTable(con, "t")
  expect_s3_class(out$d, "POSIXct")
  expect_equal(as.Date(out$d, tz = "UTC"), days)
})

test_that("integers beyond 32 bits follow the bigint setting", {
  sql <- "SELECT 9223372036854775807 AS big"

  con <- local_con()
  out <- dbGetQuery(con, sql)
  expect_identical(dbColumnInfo(dbSendQuery(con, sql))$type, "integer64")
  expect_identical(class(out$big), "integer64")
  skip_if_not_installed("bit64")
  expect_true(bit64::is.integer64(out$big))
  expect_equal(as.character(out$big), "9223372036854775807")

  con_num <- local_con(bigint = "numeric")
  out_num <- dbGetQuery(con_num, sql)
  expect_type(out_num$big, "double")
  expect_equal(out_num$big, 9223372036854775807)

  con_chr <- local_con(bigint = "character")
  out_chr <- dbGetQuery(con_chr, sql)
  expect_identical(out_chr$big, "9223372036854775807")
})

test_that("a column holding mixed types is widened", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT 1 AS x UNION ALL SELECT 'a' AS x")
  expect_type(out$x, "character")
  expect_identical(out$x, c("1", "a"))

  mixed <- dbGetQuery(con, "SELECT 1 AS x UNION ALL SELECT 2.5 AS x")
  expect_type(mixed$x, "double")
  expect_equal(mixed$x, c(1, 2.5))
})

test_that("a column of NULLs is logical NA", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT NULL AS x")
  expect_type(out$x, "logical")
  expect_true(is.na(out$x))
})

test_that("JSON comes back as text", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT '{\"a\":1}' AS j")
  expect_type(out$j, "character")
  expect_identical(out$j, '{"a":1}')
})

test_that("a VECTOR column comes back as a list of numeric vectors", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE v (id INTEGER, emb VECTOR(3))")
  dbExecute(con, "INSERT INTO v VALUES (1, '[1.0, 2.0, 3.0]')")

  out <- dbGetQuery(con, "SELECT emb FROM v")
  expect_type(out$emb, "list")
  expect_length(out$emb, 1L)
  expect_equal(out$emb[[1]], c(1, 2, 3))
})

test_that("text keeps its encoding and embedded quotes", {
  con <- local_con()
  values <- c("café", "it''s", "a\nb", "")
  dbWriteTable(con, "t", data.frame(s = values, stringsAsFactors = FALSE))
  expect_identical(dbReadTable(con, "t")$s, values)
})

test_that("column names are taken from the query", {
  con <- local_con()
  out <- dbGetQuery(con, "SELECT 1 AS one, 2 AS two")
  expect_identical(names(out), c("one", "two"))
  expect_identical(nrow(out), 1L)
})
