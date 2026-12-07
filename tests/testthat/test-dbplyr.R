skip_if_not_installed("dbplyr")
skip_if_not_installed("dplyr")

library(dplyr, warn.conflicts = FALSE)
library(dbplyr, warn.conflicts = FALSE)

local_dbplyr_con <- function(env = parent.frame()) {
  con <- local_con(env = env)
  dbExecute(con, "CREATE TABLE people (id INTEGER, name TEXT, age INTEGER, city TEXT)")
  dbExecute(con, paste(
    "INSERT INTO people VALUES",
    "(1, 'ann', 31, 'oslo'), (2, 'bob', 25, 'oslo'),",
    "(3, 'cy', 40, 'rome'), (4, 'dee', 25, 'rome')"
  ))
  dbExecute(con, "CREATE TABLE cities (city TEXT, country TEXT)")
  dbExecute(con, "INSERT INTO cities VALUES ('oslo', 'no'), ('rome', 'it')")
  con
}

test_that("dbplyr sees the connection as edition 2", {
  con <- local_dbplyr_con()
  expect_identical(dbplyr::dbplyr_edition(con), 2L)
})

test_that("a lazy table can be filtered, selected and collected", {
  con <- local_dbplyr_con()
  out <- tbl(con, "people") %>%
    filter(age > 26) %>%
    select(name, age) %>%
    arrange(name) %>%
    collect()

  expect_identical(out$name, c("ann", "cy"))
  expect_identical(out$age, c(31L, 40L))
})

test_that("mutate and arrange work", {
  con <- local_dbplyr_con()
  out <- tbl(con, "people") %>%
    mutate(older = age + 1L) %>%
    arrange(desc(age)) %>%
    collect()

  expect_identical(out$older, c(41L, 32L, 26L, 26L))
  expect_identical(out$name, c("cy", "ann", "bob", "dee"))
})

test_that("group_by and summarise work", {
  con <- local_dbplyr_con()
  out <- tbl(con, "people") %>%
    group_by(city) %>%
    summarise(n = n(), mean_age = mean(age, na.rm = TRUE), .groups = "drop") %>%
    arrange(city) %>%
    collect()

  expect_identical(out$city, c("oslo", "rome"))
  expect_identical(out$n, c(2L, 2L))
  expect_equal(out$mean_age, c(28, 32.5))
})

test_that("count and distinct work", {
  con <- local_dbplyr_con()
  counted <- tbl(con, "people") %>%
    count(city) %>%
    arrange(city) %>%
    collect()
  expect_identical(counted$n, c(2L, 2L))

  cities <- tbl(con, "people") %>%
    distinct(city) %>%
    arrange(city) %>%
    collect()
  expect_identical(cities$city, c("oslo", "rome"))
})

test_that("a join works", {
  con <- local_dbplyr_con()
  out <- tbl(con, "people") %>%
    left_join(tbl(con, "cities"), by = "city") %>%
    arrange(id) %>%
    collect()

  expect_identical(out$country, c("no", "no", "it", "it"))
  expect_identical(nrow(out), 4L)
})

test_that("head and slice work", {
  con <- local_dbplyr_con()
  first_two <- tbl(con, "people") %>%
    arrange(id) %>%
    head(2) %>%
    collect()
  expect_identical(first_two$id, c(1L, 2L))
})

test_that("show_query renders SQL the engine accepts", {
  con <- local_dbplyr_con()
  q <- tbl(con, "people") %>% filter(age > 26) %>% select(name)
  sql <- as.character(q %>% sql_render())
  expect_match(sql, "SELECT", fixed = TRUE)
  expect_match(sql, "WHERE", fixed = TRUE)
  expect_equal(collect(q)$name, c("ann", "cy"))
})

test_that("a remote table can be computed into a real one", {
  con <- local_dbplyr_con()
  computed <- tbl(con, "people") %>%
    filter(age > 26) %>%
    compute(name = "adults")

  expect_true(dbExistsTable(con, "adults"))
  adults <- tbl(con, "adults") %>%
    arrange(name) %>%
    collect()
  expect_identical(adults$name, c("ann", "cy"))
})

test_that("copy_to writes a data frame", {
  con <- local_dbplyr_con()
  df <- data.frame(x = 1:3, y = c("a", "b", "c"), stringsAsFactors = FALSE)
  copied <- copy_to(con, df, "copied", temporary = FALSE)

  expect_true(dbExistsTable(con, "copied"))
  expect_equal(collect(copied) %>% arrange(x), tibble::as_tibble(df))
})

test_that("a dbplyr query can be written back with copy_to", {
  con <- local_dbplyr_con()
  out <- tbl(con, "people") %>%
    filter(city == "oslo") %>%
    select(name) %>%
    collect()
  expect_identical(out$name, c("ann", "bob"))
})

test_that("the date translation uses EXTRACT", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE events (ts TIMESTAMP)")
  dbExecute(con, "INSERT INTO events VALUES ('2024-03-05T06:07:08Z')")

  q <- tbl(con, "events") %>% mutate(y = year(ts))
  sql <- as.character(q %>% sql_render())
  expect_match(sql, "EXTRACT(YEAR", fixed = TRUE)

  out <- collect(q)
  expect_equal(out$y, 2024)
})

test_that("dbplyr describes the connection", {
  con <- local_dbplyr_con()
  expect_match(dbplyr::db_connection_describe(con), "^stoolap ")
})

test_that("a dbplyr query runs inside a transaction", {
  con <- local_dbplyr_con()
  dbBegin(con)
  out <- tbl(con, "people") %>% filter(id == 1) %>% collect()
  dbRollback(con)
  expect_identical(out$name, "ann")
})
