# A fresh in-memory connection, disconnected when the test ends.
local_con <- function(..., env = parent.frame()) {
  con <- DBI::dbConnect(rstoolap::Stoolap(), ...)
  withr::defer(DBI::dbDisconnect(con), envir = env)
  con
}

# A data frame covering the types the package round-trips.
test_frame <- function() {
  data.frame(
    i = c(1L, 2L, NA_integer_),
    d = c(1.5, 2.5, NA_real_),
    s = c("a", "b", NA_character_),
    l = c(TRUE, FALSE, NA),
    stringsAsFactors = FALSE
  )
}
