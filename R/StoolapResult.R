#' The Stoolap result set
#'
#' The result of \code{\link[DBI]{dbSendQuery}()} or
#' \code{\link[DBI]{dbSendStatement}()}. Stoolap hands the whole result to the
#' package when the statement is sent, so \code{dbFetch()} never touches the
#' database again.
#'
#' @keywords internal
#' @export
setClass("StoolapResult",
  contains = "DBIResult",
  slots = c(
    ptr = "externalptr",
    conn = "StoolapConnection",
    statement = "character"
  )
)

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbIsValid
#' @export
setMethod("dbIsValid", "StoolapResult", function(dbObj, ...) {
  .Call(C_result_valid, dbObj@ptr)
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbFetch
#' @export
setMethod("dbFetch", "StoolapResult", function(res, n = -1, ...) {
  if (!dbIsValid(res)) {
    stop("The result has been cleared", call. = FALSE)
  }
  if (length(n) != 1L || is.na(n) || !is.finite(n) || n < 0) {
    n <- -1
  }
  cols <- .Call(C_fetch, res@ptr, as.double(n))
  as_data_frame(cols, attr(cols, "rows"))
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbClearResult
#' @export
setMethod("dbClearResult", "StoolapResult", function(res, ...) {
  if (dbIsValid(res)) {
    .Call(C_clear_result, res@ptr)
  }
  invisible(TRUE)
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbColumnInfo
#' @export
setMethod("dbColumnInfo", "StoolapResult", function(res, ...) {
  info <- .Call(C_result_info, res@ptr)
  data.frame(
    name = info$names,
    type = info$types,
    stringsAsFactors = FALSE
  )
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbGetRowsAffected
#' @export
setMethod("dbGetRowsAffected", "StoolapResult", function(res, ...) {
  as.integer(.Call(C_result_info, res@ptr)$affected)
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbGetRowCount
#' @export
setMethod("dbGetRowCount", "StoolapResult", function(res, ...) {
  as.integer(.Call(C_result_info, res@ptr)$fetched)
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbHasCompleted
#' @export
setMethod("dbHasCompleted", "StoolapResult", function(res, ...) {
  info <- .Call(C_result_info, res@ptr)
  info$fetched >= info$nrows
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbGetStatement
#' @export
setMethod("dbGetStatement", "StoolapResult", function(res, ...) {
  res@statement
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbGetInfo
#' @export
setMethod("dbGetInfo", "StoolapResult", function(dbObj, ...) {
  info <- .Call(C_result_info, dbObj@ptr)
  list(
    statement = dbObj@statement,
    row.count = as.integer(info$fetched),
    rows.affected = as.integer(info$affected),
    has.completed = info$fetched >= info$nrows,
    is.query = !info$is_statement
  )
})

#' @rdname StoolapResult-class
#' @inheritParams DBI::dbBind
#' @export
setMethod("dbBind", "StoolapResult", function(res, params, ...) {
  stop("dbBind() is not supported: pass params to dbSendQuery() or dbGetQuery()",
    call. = FALSE
  )
})
