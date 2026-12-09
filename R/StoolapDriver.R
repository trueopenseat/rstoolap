#' @keywords internal
#' @import DBI
#' @import methods
#' @useDynLib rstoolap, .registration = TRUE
"_PACKAGE"

#' The Stoolap database driver
#'
#' Stoolap is an embedded SQL database written in Rust. \code{Stoolap()} returns
#' a \pkg{DBI} driver that opens an in-memory or a file-backed database.
#'
#' @section Connection arguments:
#' \code{dbConnect()} takes \code{dbname} plus the following:
#' \describe{
#'   \item{\code{bigint}}{How a 64-bit integer that does not fit in a 32-bit R
#'     integer is returned: \code{"integer64"} (the default, a \pkg{bit64}
#'     \code{integer64}), \code{"numeric"} or \code{"character"}.}
#'   \item{\code{sync_mode}, \code{compression}, \code{wal_flush_trigger},
#'     \code{checkpoint_interval}}{Passed through to a file database as the
#'     query parameters of the same name.}
#' }
#'
#' @examples
#' con <- DBI::dbConnect(Stoolap())
#' DBI::dbWriteTable(con, "mtcars", mtcars)
#' DBI::dbGetQuery(con, "SELECT COUNT(*) AS n FROM mtcars")
#' DBI::dbDisconnect(con)
#'
#' @export
setClass("StoolapDriver", contains = "DBIDriver")

#' @rdname StoolapDriver-class
#' @export
Stoolap <- function() {
  new("StoolapDriver")
}

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbConnect
#' @param dbname The database to open. \code{":memory:"} (the default) and
#'   \code{"memory://"} open a private in-memory database; any other value is
#'   a file path, or a full Stoolap DSN such as
#'   \code{"file:///tmp/example?sync_mode=full"}.
#' @param bigint How to return integers that do not fit in 32 bits.
#' @param sync_mode,compression,wal_flush_trigger,checkpoint_interval Optional
#'   settings for a file database.
#' @export
setMethod(
  "dbConnect", "StoolapDriver",
  function(drv, dbname = ":memory:", ...,
           bigint = c("integer64", "numeric", "character"),
           sync_mode = NULL, compression = NULL,
           wal_flush_trigger = NULL, checkpoint_interval = NULL) {
    bigint <- match.arg(bigint)
    dsn <- stoolap_dsn(
      dbname,
      sync_mode = sync_mode, compression = compression,
      wal_flush_trigger = wal_flush_trigger,
      checkpoint_interval = checkpoint_interval
    )
    ptr <- .Call(C_open, dsn)
    new("StoolapConnection",
      ptr = ptr, dbname = as.character(dbname), dsn = dsn,
      bigint = bigint_code(bigint)
    )
  }
)

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbDisconnect
#' @export
setMethod("dbUnloadDriver", "StoolapDriver", function(drv, ...) {
  TRUE
})

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbIsValid
#' @export
setMethod("dbIsValid", "StoolapDriver", function(dbObj, ...) {
  TRUE
})

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbGetInfo
#' @export
setMethod("dbGetInfo", "StoolapDriver", function(dbObj, ...) {
  list(
    driver = "Stoolap",
    db.version = stoolap_version(),
    stoolap.version = stoolap_version()
  )
})

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbListConnections
#' @export
setMethod("dbListConnections", "StoolapDriver", function(drv, ...) {
  list()
})

#' @rdname StoolapDriver-class
#' @inheritParams DBI::dbDataType
#' @export
setMethod("dbDataType", "StoolapDriver", function(dbObj, obj, ...) {
  if (is.data.frame(obj)) {
    return(vapply(obj, function(x) stoolap_type(x), character(1)))
  }
  stoolap_type(obj)
})
