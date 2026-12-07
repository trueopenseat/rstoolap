# dbplyr support.
#
# dbplyr asks a connection which dialect it speaks. A backend that answers
# nothing gets the standard SQL translation, which is what Stoolap wants: it
# accepts the double-quoted identifiers and the CAST types dbplyr emits. Only
# the pieces where Stoolap differs are overridden here.

#' @exportS3Method dbplyr::dbplyr_edition
dbplyr_edition.StoolapConnection <- function(con) {
  2L
}

#' @exportS3Method dbplyr::sql_query_save
sql_query_save.StoolapConnection <- function(con, sql, name, temporary = TRUE, ...) {
  # Stoolap has no temporary tables, so compute() creates a real one.
  dbplyr::sql_glue2(con, "CREATE TABLE {.tbl {name}} AS\n{sql}")
}

#' @exportS3Method dbplyr::db_connection_describe
db_connection_describe.StoolapConnection <- function(con, ...) {
  paste0("stoolap ", stoolap_version(), " [", con@dbname, "]")
}

#' @exportS3Method dbplyr::sql_translation
sql_translation.StoolapConnection <- function(con) {
  base <- dbplyr::sql_translation(structure(list(), class = "DBIConnection"))

  dbplyr::sql_variant(
    dbplyr::sql_translator(
      .parent = base$scalar,
      # EXTRACT is the only date-part syntax Stoolap has; the standard
      # translation reaches for functions it does not define.
      year = function(x) dbplyr::sql_glue("EXTRACT(YEAR FROM {x})"),
      month = function(x) dbplyr::sql_glue("EXTRACT(MONTH FROM {x})"),
      day = function(x) dbplyr::sql_glue("EXTRACT(DAY FROM {x})"),
      mday = function(x) dbplyr::sql_glue("EXTRACT(DAY FROM {x})"),
      hour = function(x) dbplyr::sql_glue("EXTRACT(HOUR FROM {x})"),
      minute = function(x) dbplyr::sql_glue("EXTRACT(MINUTE FROM {x})"),
      second = function(x) dbplyr::sql_glue("EXTRACT(SECOND FROM {x})")
    ),
    base$aggregate,
    base$window
  )
}
