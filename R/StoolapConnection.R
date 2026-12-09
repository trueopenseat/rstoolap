#' The Stoolap connection
#'
#' A connection to a Stoolap database, opened by
#' \code{\link[DBI]{dbConnect}(Stoolap(), ...)}.
#'
#' @keywords internal
#' @export
setClass("StoolapConnection",
  contains = "DBIConnection",
  slots = c(
    ptr = "externalptr",
    dbname = "character",
    dsn = "character",
    bigint = "integer"
  )
)

check_connection <- function(conn) {
  if (!.Call(C_is_open, conn@ptr)) {
    stop("The connection is closed", call. = FALSE)
  }
  invisible(conn)
}

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbDisconnect
#' @export
setMethod("dbDisconnect", "StoolapConnection", function(conn, ...) {
  if (.Call(C_is_open, conn@ptr)) {
    .Call(C_close, conn@ptr)
  }
  invisible(TRUE)
})

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbIsValid
#' @export
setMethod("dbIsValid", "StoolapConnection", function(dbObj, ...) {
  .Call(C_is_open, dbObj@ptr)
})

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbGetInfo
#' @export
setMethod("dbGetInfo", "StoolapConnection", function(dbObj, ...) {
  list(
    dbname = dbObj@dbname,
    dsn = dbObj@dsn,
    db.version = stoolap_version(),
    stoolap.version = stoolap_version(),
    in.transaction = .Call(C_in_transaction, dbObj@ptr)
  )
})

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbSendQuery
#' @param params A list of values bound to the \code{?} placeholders of
#'   \code{statement}, in order.
#' @export
setMethod(
  "dbSendQuery", signature("StoolapConnection", "character"),
  function(conn, statement, params = NULL, ...) {
    check_connection(conn)
    new("StoolapResult",
      ptr = .Call(C_query, conn@ptr, statement, normalize_params(params),
        FALSE, conn@bigint
      ),
      conn = conn, statement = statement
    )
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbSendStatement
#' @export
setMethod(
  "dbSendStatement", signature("StoolapConnection", "character"),
  function(conn, statement, params = NULL, ...) {
    check_connection(conn)
    new("StoolapResult",
      ptr = .Call(C_query, conn@ptr, statement, normalize_params(params),
        TRUE, conn@bigint
      ),
      conn = conn, statement = statement
    )
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbListTables
#' @export
setMethod("dbListTables", "StoolapConnection", function(conn, ...) {
  check_connection(conn)
  res <- dbGetQuery(conn, "SHOW TABLES")
  tables <- as.character(res[[1]])
  # ANALYZE creates _sys_table_stats and _sys_column_stats; they are the
  # engine's, not the user's.
  tables[!startsWith(tables, "_sys_")]
})

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbExistsTable
#' @export
setMethod(
  "dbExistsTable", signature("StoolapConnection", "character"),
  function(conn, name, ...) {
    check_connection(conn)
    tolower(plain_name(name)) %in% tolower(dbListTables(conn))
  }
)

#' @rdname StoolapConnection-class
#' @export
setMethod(
  "dbExistsTable", signature("StoolapConnection", "Id"),
  function(conn, name, ...) {
    dbExistsTable(conn, id_table_name(name))
  }
)

# The last component of an Id: Stoolap has no schemas.
id_table_name <- function(x) {
  parts <- unlist(x@name)
  as.character(parts[[length(parts)]])
}

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbListFields
#' @export
setMethod(
  "dbListFields", signature("StoolapConnection", "character"),
  function(conn, name, ...) {
    check_connection(conn)
    res <- dbSendQuery(conn, paste0("SELECT * FROM ", quote_ident(name), " LIMIT 0"))
    on.exit(dbClearResult(res))
    dbColumnInfo(res)$name
  }
)

#' @rdname StoolapConnection-class
#' @export
setMethod(
  "dbListFields", signature("StoolapConnection", "Id"),
  function(conn, name, ...) {
    dbListFields(conn, id_table_name(name))
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbRemoveTable
#' @export
setMethod(
  "dbRemoveTable", signature("StoolapConnection", "character"),
  function(conn, name, ...) {
    check_connection(conn)
    dbExecute(conn, paste0("DROP TABLE ", quote_ident(name)))
    invisible(TRUE)
  }
)

#' @rdname StoolapConnection-class
#' @export
setMethod(
  "dbRemoveTable", signature("StoolapConnection", "Id"),
  function(conn, name, ...) {
    dbRemoveTable(conn, id_table_name(name))
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbReadTable
#' @export
setMethod(
  "dbReadTable", signature("StoolapConnection", "character"),
  function(conn, name, ...) {
    check_connection(conn)
    dbGetQuery(conn, paste0("SELECT * FROM ", quote_ident(name)))
  }
)

#' @rdname StoolapConnection-class
#' @export
setMethod(
  "dbReadTable", signature("StoolapConnection", "Id"),
  function(conn, name, ...) {
    dbReadTable(conn, id_table_name(name))
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbWriteTable
#' @param overwrite Drop an existing table of that name first.
#' @param append Insert into an existing table instead of creating one.
#' @param row.names \code{NA} (the default) adds a \code{row_names} column only
#'   when the data frame has non-automatic row names.
#' @param field.types A named character vector of SQL types, one per column.
#' @param temporary Ignored: Stoolap has no temporary tables.
#' @export
setMethod(
  "dbWriteTable", signature("StoolapConnection", "character", "data.frame"),
  function(conn, name, value, overwrite = FALSE, append = FALSE, ...,
           row.names = NA, field.types = NULL, temporary = FALSE) {
    check_connection(conn)
    if (overwrite && append) {
      stop("Set either overwrite or append, not both", call. = FALSE)
    }

    rn <- row_names_column(value, row.names)
    if (!is.null(rn)) {
      value[["row_names"]] <- as.character(rn)
    }
    cols <- prepare_columns(value)

    if (!append) {
      if (overwrite && dbExistsTable(conn, name)) {
        dbRemoveTable(conn, name)
      }
      types <- if (is.null(field.types)) {
        # Taken from value, not from cols: prepare_columns() has already
        # wrapped every VECTOR element by then.
        vapply(value, stoolap_column_type, character(1))
      } else {
        if (is.null(names(field.types)) || !all(names(cols) %in% names(field.types))) {
          stop("field.types must be named with every column of value",
            call. = FALSE
          )
        }
        field.types[names(cols)]
      }
      dbExecute(conn, paste0(
        "CREATE TABLE ", quote_ident(name), " (",
        paste(paste0(quote_ident(names(types)), " ", types), collapse = ", "),
        ")"
      ))
    }

    append_rows(conn, name, cols)
    invisible(TRUE)
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbAppendTable
#' @export
setMethod(
  "dbAppendTable", signature("StoolapConnection", "character", "data.frame"),
  function(conn, name, value, ..., row.names = NULL) {
    check_connection(conn)
    cols <- prepare_columns(value)
    append_rows(conn, name, cols)
    invisible(TRUE)
  }
)

append_rows <- function(conn, name, cols) {
  n <- if (length(cols) > 0L) length(cols[[1L]]) else 0L
  if (n == 0L) {
    return(invisible(0))
  }
  sql <- paste0(
    "INSERT INTO ", quote_ident(name), " (",
    paste(quote_ident(names(cols)), collapse = ", "),
    ") VALUES (", paste(rep("?", length(cols)), collapse = ", "), ")"
  )
  invisible(.Call(C_append, conn@ptr, sql, cols, as.double(n)))
}

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbBegin
#' @param isolation \code{"read_committed"} (the default) or
#'   \code{"snapshot"}.
#' @export
setMethod(
  "dbBegin", "StoolapConnection",
  function(conn, ..., isolation = c("read_committed", "snapshot")) {
    check_connection(conn)
    iso <- match.arg(isolation)
    .Call(C_begin, conn@ptr, if (iso == "snapshot") 1L else 0L)
    invisible(TRUE)
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbCommit
#' @export
setMethod("dbCommit", "StoolapConnection", function(conn, ...) {
  check_connection(conn)
  .Call(C_commit, conn@ptr)
  invisible(TRUE)
})

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbRollback
#' @export
setMethod("dbRollback", "StoolapConnection", function(conn, ...) {
  check_connection(conn)
  .Call(C_rollback, conn@ptr)
  invisible(TRUE)
})

#' Whether a transaction is open
#'
#' @param conn A \code{\linkS4class{StoolapConnection}}.
#' @return \code{TRUE} when a transaction is open.
#' @export
stoolap_in_transaction <- function(conn) {
  .Call(C_in_transaction, conn@ptr)
}

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbQuoteString
#' @export
setMethod(
  "dbQuoteString", signature("StoolapConnection", "character"),
  function(conn, x, ...) {
    if (length(x) == 0L) {
      return(DBI::SQL(character()))
    }
    out <- paste0("'", gsub("'", "''", enc2utf8(x), fixed = TRUE), "'")
    out[is.na(x)] <- "NULL"
    DBI::SQL(out, names = names(x))
  }
)

#' @rdname StoolapConnection-class
#' @inheritParams DBI::dbQuoteLiteral
#' @export
setMethod("dbQuoteLiteral", "StoolapConnection", function(conn, x, ...) {
  if (inherits(x, "SQL")) {
    return(x)
  }
  if (is.null(x)) {
    return(DBI::SQL("NULL"))
  }
  if (is.factor(x)) {
    x <- as.character(x)
  }
  if (is.character(x)) {
    return(dbQuoteString(conn, x))
  }
  if (is.logical(x)) {
    out <- ifelse(x, "TRUE", "FALSE")
    out[is.na(x)] <- "NULL"
    return(DBI::SQL(out))
  }
  if (inherits(x, "POSIXt")) {
    return(dbQuoteString(conn, format(as.POSIXct(x, tz = "UTC"),
      "%Y-%m-%dT%H:%M:%OS6Z"
    )))
  }
  if (inherits(x, "Date")) {
    return(dbQuoteString(conn, format(x, "%Y-%m-%d")))
  }
  if (is.numeric(x)) {
    out <- as.character(x)
    out[is.na(x)] <- "NULL"
    return(DBI::SQL(out))
  }
  stop("Cannot quote a value of class ",
    paste(class(x), collapse = "/"),
    call. = FALSE
  )
})
