test_that("dbWriteTable creates a table and round-trips", {
  con <- local_con()
  df <- test_frame()
  expect_true(dbWriteTable(con, "t", df))
  expect_true(dbExistsTable(con, "t"))
  expect_equal(dbReadTable(con, "t"), df)
})

test_that("dbWriteTable refuses to clobber by default", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1L))
  expect_error(dbWriteTable(con, "t", data.frame(x = 2L)), "already exists|exists")
})

test_that("overwrite replaces the table", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1:3))
  dbWriteTable(con, "t", data.frame(x = 9L), overwrite = TRUE)
  expect_equal(dbReadTable(con, "t")$x, 9L)
})

test_that("append adds rows to an existing table", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1:2))
  dbWriteTable(con, "t", data.frame(x = 3:4), append = TRUE)
  expect_equal(dbReadTable(con, "t")$x, 1:4)
})

test_that("overwrite and append cannot be combined", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1L))
  expect_error(
    dbWriteTable(con, "t", data.frame(x = 2L), overwrite = TRUE, append = TRUE),
    "not both"
  )
})

test_that("dbAppendTable adds rows", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1:2))
  expect_true(dbAppendTable(con, "t", data.frame(x = 3:4)))
  expect_equal(dbReadTable(con, "t")$x, 1:4)
})

test_that("an empty data frame creates an empty table", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = integer(0), y = character(0)))
  expect_true(dbExistsTable(con, "t"))
  out <- dbReadTable(con, "t")
  expect_identical(nrow(out), 0L)
  expect_identical(names(out), c("x", "y"))
})

test_that("row names are added only when asked for", {
  con <- local_con()
  named <- data.frame(x = 1:2, row.names = c("a", "b"))
  plain <- data.frame(x = 1:2)

  # Automatic row names are not worth a column.
  dbWriteTable(con, "plain", plain)
  expect_identical(names(dbReadTable(con, "plain")), "x")

  # Row names that were set are kept under row.names = NA.
  dbWriteTable(con, "named", named)
  expect_identical(names(dbReadTable(con, "named")), c("x", "row_names"))
  expect_identical(dbReadTable(con, "named")$row_names, c("a", "b"))

  dbWriteTable(con, "forced", plain, row.names = TRUE)
  expect_identical(names(dbReadTable(con, "forced")), c("x", "row_names"))
  expect_identical(dbReadTable(con, "forced")$row_names, c("1", "2"))

  dbWriteTable(con, "off", named, row.names = FALSE)
  expect_identical(names(dbReadTable(con, "off")), "x")

  dbWriteTable(con, "explicit", plain, row.names = c("p", "q"))
  expect_identical(dbReadTable(con, "explicit")$row_names, c("p", "q"))

  expect_error(
    dbWriteTable(con, "bad", plain, row.names = c("p")),
    "one entry per row"
  )
})

test_that("field.types overrides the inferred types", {
  con <- local_con()
  dbWriteTable(con, "t", data.frame(x = 1L), field.types = c(x = "TEXT"))
  info <- dbGetQuery(con, "DESCRIBE t")
  expect_identical(info$Type, "TEXT")
})

test_that("field.types must name every column", {
  con <- local_con()
  expect_error(
    dbWriteTable(con, "t", data.frame(x = 1L, y = 2L), field.types = c(x = "INTEGER")),
    "field.types"
  )
})

test_that("factors are written as text", {
  con <- local_con()
  df <- data.frame(f = factor(c("a", "b")))
  dbWriteTable(con, "t", df)
  out <- dbReadTable(con, "t")
  expect_type(out$f, "character")
  expect_identical(out$f, c("a", "b"))
})

test_that("a VECTOR column round-trips", {
  con <- local_con()
  df <- data.frame(id = 1:2)
  df$v <- list(c(1, 2, 3), c(4, 5, 6))
  dbWriteTable(con, "t", df)

  out <- dbReadTable(con, "t")
  expect_type(out$v, "list")
  expect_equal(out$v[[1]], c(1, 2, 3))
  expect_equal(out$v[[2]], c(4, 5, 6))
})

test_that("a table name with a quote round-trips", {
  con <- local_con()
  name <- 'we"ird'
  dbWriteTable(con, name, data.frame(x = 1L))
  expect_true(dbExistsTable(con, name))
  expect_equal(dbReadTable(con, name)$x, 1L)
})

test_that("mtcars round-trips", {
  con <- local_con()
  dbWriteTable(con, "mtcars", mtcars, row.names = FALSE)
  out <- dbReadTable(con, "mtcars")
  expect_equal(nrow(out), nrow(mtcars))
  expect_identical(names(out), names(mtcars))
  expect_equal(out$mpg, mtcars$mpg)
  expect_equal(out$cyl, mtcars$cyl)

  # mtcars has real row names, so the default keeps them.
  dbWriteTable(con, "mtcars_rn", mtcars)
  expect_identical(
    names(dbReadTable(con, "mtcars_rn")),
    c(names(mtcars), "row_names")
  )
  expect_identical(dbReadTable(con, "mtcars_rn")$row_names, rownames(mtcars))
})
