# Internal helpers shared by the connection and result methods.

bigint_code <- function(x) {
  switch(x,
    numeric = 0L,
    integer64 = 1L,
    character = 2L,
    stop("unknown bigint setting: ", x, call. = FALSE)
  )
}

stoolap_version <- function() {
  .Call(C_stoolap_version)
}

# Turns a DBI dbname into a Stoolap DSN.
stoolap_dsn <- function(dbname,
                        sync_mode = NULL, compression = NULL,
                        wal_flush_trigger = NULL, checkpoint_interval = NULL) {
  if (!is.character(dbname) || length(dbname) != 1L || is.na(dbname)) {
    stop("dbname must be a single string", call. = FALSE)
  }

  if (dbname %in% c(":memory:", "", "memory://")) {
    return("memory://")
  }

  if (grepl("^(memory|file)://", dbname)) {
    dsn <- dbname
  } else {
    # The engine takes everything after "file://" as the path, so the path is
    # appended as it stands: on Unix it already starts with a slash, giving
    # file:///tmp/x, and on Windows it starts with a drive letter, giving
    # file://C:/x. A slash in front of the drive letter would make Windows
    # reject the path.
    path <- normalizePath(dbname, mustWork = FALSE, winslash = "/")
    dsn <- paste0("file://", path)
  }

  opts <- c(
    sync_mode = sync_mode,
    compression = compression,
    wal_flush_trigger = wal_flush_trigger,
    checkpoint_interval = checkpoint_interval
  )
  opts <- opts[!vapply(opts, is.null, logical(1))]
  if (length(opts) > 0) {
    sep <- if (grepl("?", dsn, fixed = TRUE)) "&" else "?"
    dsn <- paste0(dsn, sep, paste(names(opts), opts, sep = "=", collapse = "&"))
  }
  dsn
}

# The SQL type of an R vector, as DBI's dbDataType() reports it.
stoolap_type <- function(obj) {
  if (is.null(obj)) {
    return("TEXT")
  }
  if (inherits(obj, "integer64")) {
    return("INTEGER")
  }
  if (is.list(obj)) {
    if (all(vapply(obj, function(x) is.numeric(x) && !is.object(x), logical(1)))) {
      return("VECTOR")
    }
    stop("Only a list of plain numeric vectors can be stored as a VECTOR column",
      call. = FALSE
    )
  }
  if (is.factor(obj) || is.character(obj)) {
    return("TEXT")
  }
  if (is.logical(obj)) {
    return("BOOLEAN")
  }
  if (is.integer(obj)) {
    return("INTEGER")
  }
  if (is.numeric(obj)) {
    return("FLOAT")
  }
  if (inherits(obj, "Date") || inherits(obj, "POSIXt")) {
    return("TIMESTAMP")
  }
  if (is.raw(obj)) {
    stop("Stoolap has no binary column type; store the data as TEXT or JSON",
      call. = FALSE
    )
  }
  stop("Unsupported column type: ", paste(class(obj), collapse = "/"),
    call. = FALSE
  )
}

# The type a column is created with. A VECTOR column carries its dimension
# when every element has the same length.
stoolap_column_type <- function(col) {
  type <- stoolap_type(col)
  if (type == "VECTOR") {
    dims <- vapply(col, length, integer(1))
    if (length(dims) > 0L && length(unique(dims)) == 1L) {
      return(paste0("VECTOR(", dims[[1L]], ")"))
    }
  }
  type
}

# DBI params are scalars; a few R classes need converting before they reach the
# C bridge. Anything that is already one of the types marshal() understands is
# passed through untouched.
normalize_param <- function(x) {
  if (is.null(x)) {
    return(NULL)
  }
  if (is.factor(x)) {
    return(as.character(x))
  }
  if (inherits(x, "POSIXlt")) {
    return(as.POSIXct(x))
  }
  if (inherits(x, "difftime")) {
    return(as.numeric(x))
  }
  if (is.list(x)) {
    return(x)
  }
  if (is.raw(x)) {
    stop("Stoolap has no binary type; pass the data as TEXT or JSON",
      call. = FALSE
    )
  }
  if (length(x) != 1L) {
    stop("Each parameter must be a length-one vector, or a list holding a ",
      "numeric vector for a VECTOR value",
      call. = FALSE
    )
  }
  if (is.object(x) && !inherits(x, c("integer64", "POSIXct", "Date"))) {
    stop("Unsupported parameter class: ", paste(class(x), collapse = "/"),
      call. = FALSE
    )
  }
  x
}

normalize_params <- function(params) {
  if (is.null(params)) {
    return(list())
  }
  if (!is.list(params)) {
    stop("params must be a list", call. = FALSE)
  }
  lapply(params, normalize_param)
}

# Column preparation for dbWriteTable() and dbAppendTable(). A list column
# becomes a list of one-element lists, which is how the C bridge is told that
# the value is a VECTOR rather than a scalar.
prepare_columns <- function(value) {
  lapply(value, function(col) {
    if (is.factor(col)) {
      return(as.character(col))
    }
    if (inherits(col, "POSIXlt")) {
      return(as.POSIXct(col))
    }
    if (inherits(col, "difftime")) {
      return(as.numeric(col))
    }
    if (is.list(col)) {
      return(lapply(col, list))
    }
    col
  })
}

# The row-names column dbWriteTable() adds, or NULL when it should not.
row_names_column <- function(value, row.names) {
  if (isFALSE(row.names)) {
    return(NULL)
  }
  rn <- row.names(value)
  # row.names() gives back "1", "2", ... as text for a data frame whose row
  # names were never set, and 1L, 2L, ... for one that stores them as integers.
  automatic <- identical(rn, as.character(seq_len(nrow(value)))) ||
    identical(rn, seq_len(nrow(value)))
  if (is.na(row.names)[1] && automatic) {
    return(NULL)
  }
  if (isTRUE(row.names) || is.na(row.names)[1]) {
    return(rn)
  }
  if (is.character(row.names)) {
    if (length(row.names) != nrow(value)) {
      stop("row.names must have one entry per row", call. = FALSE)
    }
    return(row.names)
  }
  stop("row.names must be TRUE, FALSE, NA or a character vector", call. = FALSE)
}

quote_ident <- function(x) {
  # dbplyr hands over an identifier that it has already quoted, and DBI's own
  # convention is that a SQL object is passed through untouched.
  if (inherits(x, "SQL")) {
    return(as.character(x))
  }
  if (inherits(x, "Id")) {
    parts <- unlist(x@name)
    return(paste(vapply(parts, quote_ident, character(1)), collapse = "."))
  }
  paste0('"', gsub('"', '""', x, fixed = TRUE), '"')
}

# The bare name of a table, for comparing against SHOW TABLES.
plain_name <- function(x) {
  if (inherits(x, "Id")) {
    parts <- unlist(x@name)
    return(as.character(parts[[length(parts)]]))
  }
  x <- as.character(x)
  if (length(x) == 1L && grepl('^".*"$', x)) {
    x <- gsub('""', '"', substr(x, 2L, nchar(x) - 1L), fixed = TRUE)
  }
  x
}

as_data_frame <- function(cols, rows) {
  attr(cols, "rows") <- NULL
  structure(
    cols,
    class = "data.frame",
    row.names = if (rows > 0) c(NA_integer_, -as.integer(rows)) else integer(0)
  )
}
