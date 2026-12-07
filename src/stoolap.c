/*
 * rstoolap: C bridge between R and the Stoolap C API.
 *
 * The Stoolap engine is linked in as a static library built from the vendored
 * Rust sources (see src/rust). This file converts between R vectors and the
 * packed result format of stoolap_rows_fetch_all().
 *
 * A result set is materialised once, when the statement is sent, into a packed
 * buffer owned by the result handle. dbFetch() then hands out rows from that
 * buffer without touching the engine again, which keeps the R side free of
 * per-row allocations and makes every fetch independent of the connection.
 */

#define R_NO_REMAP

#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Utils.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "stoolap.h"

/* ------------------------------------------------------------------------
 * Column types
 *
 * Stoolap reports the type of every cell, not of every column, so a column
 * that holds more than one type is widened to a type that can hold them all.
 * The lattice is monotone: a column never narrows.
 * ------------------------------------------------------------------------ */

#define RT_UNKNOWN 0
#define RT_LGL     1
#define RT_INT     2
#define RT_INT64   3
#define RT_DBL     4
#define RT_CHR     5
#define RT_TIME    6
#define RT_LIST    7

/* What dbConnect(bigint = ) asks for when an INTEGER does not fit in 32 bits. */
#define BIGINT_NUMERIC 0
#define BIGINT_INT64  1
#define BIGINT_CHAR    2

static int widen(int a, int b) {
  if (a == RT_UNKNOWN) return b;
  if (b == RT_UNKNOWN) return a;
  if (a == b) return a;
  if (a == RT_LIST || b == RT_LIST) return RT_LIST;
  /* Text and timestamps absorb everything else. */
  if (a == RT_CHR || b == RT_CHR || a == RT_TIME || b == RT_TIME) return RT_CHR;

  int ra = (a == RT_LGL) ? 1 : (a == RT_INT) ? 2 : (a == RT_INT64) ? 3 : 4;
  int rb = (b == RT_LGL) ? 1 : (b == RT_INT) ? 2 : (b == RT_INT64) ? 3 : 4;
  int r = ra > rb ? ra : rb;
  return r == 1 ? RT_LGL : r == 2 ? RT_INT : r == 3 ? RT_INT64 : RT_DBL;
}

static const char *type_name(int t) {
  switch (t) {
    case RT_LGL:   return "logical";
    case RT_INT:   return "integer";
    case RT_INT64: return "integer64";
    case RT_DBL:   return "double";
    case RT_CHR:   return "character";
    case RT_TIME:  return "POSIXct";
    case RT_LIST:  return "list";
    default:       return "unknown";
  }
}

/* ------------------------------------------------------------------------
 * Handles
 * ------------------------------------------------------------------------ */

typedef struct {
  StoolapDB *db;
  StoolapTx *tx;   /* the open transaction, or NULL */
} rst_conn;

typedef struct {
  uint8_t *buf;          /* packed rows from stoolap_rows_fetch_all() */
  int64_t buf_len;
  const uint8_t *data;   /* first cell of the first row */
  const uint8_t *pos;    /* first cell of the next row to hand out */
  int64_t nrows;
  int64_t cursor;        /* rows handed out so far */
  int64_t affected;
  int ncol;
  char **names;
  int *type;             /* widened R type per column */
  int types_ready;
  int is_statement;
  int bigint;
} rst_result;

static void conn_fin(SEXP e) {
  rst_conn *c = (rst_conn *) R_ExternalPtrAddr(e);
  if (c == NULL) return;
  if (c->tx != NULL) {
    stoolap_tx_rollback(c->tx);
    c->tx = NULL;
  }
  if (c->db != NULL) {
    stoolap_close(c->db);
    c->db = NULL;
  }
  free(c);
  R_ClearExternalPtr(e);
}

static void result_free(rst_result *r) {
  if (r == NULL) return;
  if (r->buf != NULL) {
    stoolap_buffer_free(r->buf, r->buf_len);
    r->buf = NULL;
  }
  if (r->names != NULL) {
    for (int i = 0; i < r->ncol; i++) free(r->names[i]);
    free(r->names);
    r->names = NULL;
  }
  free(r->type);
  r->type = NULL;
  free(r);
}

static void result_fin(SEXP e) {
  rst_result *r = (rst_result *) R_ExternalPtrAddr(e);
  if (r == NULL) return;
  result_free(r);
  R_ClearExternalPtr(e);
}

static SEXP mk_handle(void *p, SEXP tag, R_CFinalizer_t fin) {
  SEXP e = PROTECT(R_MakeExternalPtr(p, tag, R_NilValue));
  R_RegisterCFinalizerEx(e, fin, TRUE);
  UNPROTECT(1);
  return e;
}

/* ------------------------------------------------------------------------
 * Little-endian readers
 *
 * The packed format is little-endian on every platform, so the bytes are
 * assembled by hand rather than copied, which keeps the bridge correct on a
 * big-endian host as well.
 * ------------------------------------------------------------------------ */

static uint16_t rd_u16(const uint8_t *p) {
  return (uint16_t) ((uint16_t) p[0] | ((uint16_t) p[1] << 8));
}

static uint32_t rd_u32(const uint8_t *p) {
  return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) |
         ((uint32_t) p[3] << 24);
}

static uint64_t rd_u64(const uint8_t *p) {
  uint64_t v = 0;
  for (int i = 7; i >= 0; i--) v = (v << 8) | (uint64_t) p[i];
  return v;
}

static int64_t rd_i64(const uint8_t *p) {
  return (int64_t) rd_u64(p);
}

static double rd_f64(const uint8_t *p) {
  uint64_t bits = rd_u64(p);
  double d;
  memcpy(&d, &bits, sizeof(d));
  return d;
}

static float rd_f32(const uint8_t *p) {
  uint32_t bits = rd_u32(p);
  float f;
  memcpy(&f, &bits, sizeof(f));
  return f;
}

static int fits_i32(int64_t v) {
  return v >= INT32_MIN && v <= INT32_MAX;
}

/* ------------------------------------------------------------------------
 * Result buffer
 * ------------------------------------------------------------------------ */

/* Reads the header of a packed result into r. Returns 0 on a malformed
 * buffer, in which case the caller reports the error. */
static int parse_header(rst_result *r) {
  const uint8_t *p = r->buf;
  const uint8_t *end = r->buf + r->buf_len;

  if (end - p < 4) return 0;
  uint32_t ncol = rd_u32(p);
  p += 4;
  if (ncol > 65535u) return 0;

  r->ncol = (int) ncol;
  r->names = (char **) calloc(ncol > 0 ? ncol : 1, sizeof(char *));
  r->type = (int *) calloc(ncol > 0 ? ncol : 1, sizeof(int));
  if (r->names == NULL || r->type == NULL) return 0;

  for (uint32_t j = 0; j < ncol; j++) {
    if (end - p < 2) return 0;
    uint16_t len = rd_u16(p);
    p += 2;
    if ((size_t) (end - p) < (size_t) len) return 0;
    r->names[j] = (char *) malloc((size_t) len + 1);
    if (r->names[j] == NULL) return 0;
    memcpy(r->names[j], p, len);
    r->names[j][len] = '\0';
    p += len;
    r->type[j] = RT_UNKNOWN;
  }

  if (end - p < 4) return 0;
  r->nrows = (int64_t) rd_u32(p);
  p += 4;

  r->data = p;
  r->pos = p;
  r->cursor = 0;
  return 1;
}

/* Size in bytes of the payload that follows a type tag. Returns -1 when the
 * buffer is too short for the payload. For the length-prefixed types *fixed
 * is -1 and the returned size includes the four length bytes. */
static int64_t payload_len(const uint8_t *p, const uint8_t *end, uint8_t tag,
                           int64_t *fixed) {
  switch (tag) {
    case STOOLAP_TYPE_NULL:
      *fixed = 0;
      return 0;
    case STOOLAP_TYPE_INTEGER:
    case STOOLAP_TYPE_FLOAT:
    case STOOLAP_TYPE_TIMESTAMP:
      *fixed = 8;
      return 8;
    case STOOLAP_TYPE_BOOLEAN:
      *fixed = 1;
      return 1;
    case STOOLAP_TYPE_TEXT:
    case STOOLAP_TYPE_JSON:
    case STOOLAP_TYPE_BLOB: {
      if (end - p < 4) return -1;
      int64_t len = (int64_t) rd_u32(p);
      *fixed = -1;
      if (len < 0 || (int64_t) (end - p) - 4 < len) return -1;
      return len + 4;
    }
    default:
      return -1;
  }
}

/* Walks the whole buffer once and records, per column, the narrowest R type
 * that can hold every cell. */
static void scan_types(rst_result *r) {
  const uint8_t *end = r->buf + r->buf_len;
  const uint8_t *p = r->data;

  for (int64_t i = 0; i < r->nrows; i++) {
    for (int j = 0; j < r->ncol; j++) {
      if (p >= end) return;
      uint8_t tag = *p++;
      int64_t fixed = 0;
      int64_t adv = payload_len(p, end, tag, &fixed);
      if (adv < 0) return;

      int t;
      switch (tag) {
        case STOOLAP_TYPE_NULL:
          t = RT_UNKNOWN;
          break;
        case STOOLAP_TYPE_INTEGER: {
          int64_t v = rd_i64(p);
          if (fits_i32(v)) {
            t = RT_INT;
          } else {
            t = r->bigint == BIGINT_INT64 ? RT_INT64
              : r->bigint == BIGINT_CHAR ? RT_CHR : RT_DBL;
          }
          break;
        }
        case STOOLAP_TYPE_FLOAT:
          t = RT_DBL;
          break;
        case STOOLAP_TYPE_BOOLEAN:
          t = RT_LGL;
          break;
        case STOOLAP_TYPE_TIMESTAMP:
          t = RT_TIME;
          break;
        case STOOLAP_TYPE_BLOB:
          t = RT_LIST;
          break;
        case STOOLAP_TYPE_TEXT:
        case STOOLAP_TYPE_JSON:
        default:
          t = RT_CHR;
          break;
      }
      r->type[j] = widen(r->type[j], t);
      p += (fixed >= 0) ? fixed : adv;
    }
  }
  r->types_ready = 1;
}

/* ------------------------------------------------------------------------
 * R vectors
 * ------------------------------------------------------------------------ */

static SEXP alloc_column(int type, R_xlen_t n) {
  SEXP x;
  switch (type) {
    case RT_INT:
      x = PROTECT(Rf_allocVector(INTSXP, n));
      for (R_xlen_t i = 0; i < n; i++) INTEGER(x)[i] = NA_INTEGER;
      break;
    case RT_INT64: {
      x = PROTECT(Rf_allocVector(REALSXP, n));
      int64_t na = INT64_MIN;
      for (R_xlen_t i = 0; i < n; i++) memcpy(REAL(x) + i, &na, sizeof(na));
      SEXP cls = PROTECT(Rf_mkString("integer64"));
      Rf_setAttrib(x, R_ClassSymbol, cls);
      UNPROTECT(1);
      break;
    }
    case RT_DBL:
      x = PROTECT(Rf_allocVector(REALSXP, n));
      for (R_xlen_t i = 0; i < n; i++) REAL(x)[i] = NA_REAL;
      break;
    case RT_TIME: {
      x = PROTECT(Rf_allocVector(REALSXP, n));
      for (R_xlen_t i = 0; i < n; i++) REAL(x)[i] = NA_REAL;
      SEXP cls = PROTECT(Rf_mkString("POSIXct"));
      SEXP tzone = PROTECT(Rf_mkString("UTC"));
      Rf_setAttrib(x, R_ClassSymbol, cls);
      Rf_setAttrib(x, Rf_install("tzone"), tzone);
      UNPROTECT(2);
      break;
    }
    case RT_CHR:
      x = PROTECT(Rf_allocVector(STRSXP, n));
      for (R_xlen_t i = 0; i < n; i++) SET_STRING_ELT(x, i, NA_STRING);
      break;
    case RT_LIST:
      x = PROTECT(Rf_allocVector(VECSXP, n));
      for (R_xlen_t i = 0; i < n; i++) SET_VECTOR_ELT(x, i, R_NilValue);
      break;
    case RT_LGL:
    default:
      x = PROTECT(Rf_allocVector(LGLSXP, n));
      for (R_xlen_t i = 0; i < n; i++) LOGICAL(x)[i] = NA_LOGICAL;
      break;
  }
  return x;
}

/* A cell that does not match its column's type is converted, never dropped. */
static void set_cell(SEXP col, int type, R_xlen_t i, const uint8_t *p,
                     uint8_t tag, int64_t len) {
  switch (type) {
    case RT_LGL:
      if (tag == STOOLAP_TYPE_BOOLEAN) LOGICAL(col)[i] = p[0] ? TRUE : FALSE;
      else if (tag == STOOLAP_TYPE_INTEGER) LOGICAL(col)[i] = rd_i64(p) != 0;
      else if (tag == STOOLAP_TYPE_FLOAT) LOGICAL(col)[i] = rd_f64(p) != 0;
      break;

    case RT_INT:
      if (tag == STOOLAP_TYPE_INTEGER) {
        int64_t v = rd_i64(p);
        INTEGER(col)[i] = fits_i32(v) ? (int) v : NA_INTEGER;
      } else if (tag == STOOLAP_TYPE_BOOLEAN) {
        INTEGER(col)[i] = p[0] ? 1 : 0;
      } else if (tag == STOOLAP_TYPE_FLOAT) {
        double d = rd_f64(p);
        INTEGER(col)[i] = (d >= INT32_MIN && d <= INT32_MAX) ? (int) d : NA_INTEGER;
      }
      break;

    case RT_INT64:
      if (tag == STOOLAP_TYPE_INTEGER) {
        int64_t v = rd_i64(p);
        memcpy(REAL(col) + i, &v, sizeof(v));
      } else if (tag == STOOLAP_TYPE_BOOLEAN) {
        int64_t v = p[0] ? 1 : 0;
        memcpy(REAL(col) + i, &v, sizeof(v));
      } else if (tag == STOOLAP_TYPE_FLOAT) {
        int64_t v = (int64_t) rd_f64(p);
        memcpy(REAL(col) + i, &v, sizeof(v));
      }
      break;

    case RT_DBL:
    case RT_TIME:
      if (tag == STOOLAP_TYPE_FLOAT) {
        REAL(col)[i] = rd_f64(p);
      } else if (tag == STOOLAP_TYPE_INTEGER) {
        REAL(col)[i] = (double) rd_i64(p);
      } else if (tag == STOOLAP_TYPE_BOOLEAN) {
        REAL(col)[i] = p[0] ? 1.0 : 0.0;
      } else if (tag == STOOLAP_TYPE_TIMESTAMP) {
        /* nanoseconds since the epoch, handed to R as seconds */
        REAL(col)[i] = (double) rd_i64(p) / 1e9;
      }
      break;

    case RT_CHR:
      if (tag == STOOLAP_TYPE_TEXT || tag == STOOLAP_TYPE_JSON) {
        SET_STRING_ELT(col, i, Rf_mkCharLenCE((const char *) p, (int) len, CE_UTF8));
      } else if (tag == STOOLAP_TYPE_INTEGER) {
        char buf[32];
        snprintf(buf, sizeof(buf), "%lld", (long long) rd_i64(p));
        SET_STRING_ELT(col, i, Rf_mkCharCE(buf, CE_UTF8));
      } else if (tag == STOOLAP_TYPE_FLOAT) {
        char buf[64];
        snprintf(buf, sizeof(buf), "%.17g", rd_f64(p));
        SET_STRING_ELT(col, i, Rf_mkCharCE(buf, CE_UTF8));
      } else if (tag == STOOLAP_TYPE_BOOLEAN) {
        SET_STRING_ELT(col, i, Rf_mkCharCE(p[0] ? "TRUE" : "FALSE", CE_UTF8));
      } else if (tag == STOOLAP_TYPE_TIMESTAMP) {
        /* Seconds since the epoch: exact, and it still sorts correctly. */
        char buf[64];
        double secs = (double) rd_i64(p) / 1e9;
        snprintf(buf, sizeof(buf), "%.9f", secs);
        SET_STRING_ELT(col, i, Rf_mkCharCE(buf, CE_UTF8));
      }
      break;

    case RT_LIST:
      if (tag == STOOLAP_TYPE_BLOB) {
        R_xlen_t n = (R_xlen_t) (len / 4);
        SEXP v = PROTECT(Rf_allocVector(REALSXP, n));
        for (R_xlen_t k = 0; k < n; k++) REAL(v)[k] = (double) rd_f32(p + 4 * k);
        SET_VECTOR_ELT(col, i, v);
        UNPROTECT(1);
      } else {
        /* A scalar in a vector column: keep it as a length-one element.
         * Two protections: the one alloc_column() leaves, and our own. */
        SEXP one = PROTECT(alloc_column(RT_CHR, 1));
        set_cell(one, RT_CHR, 0, p, tag, len);
        SET_VECTOR_ELT(col, i, one);
        UNPROTECT(2);
      }
      break;

    default:
      break;
  }
}

/* ------------------------------------------------------------------------
 * Parameters
 * ------------------------------------------------------------------------ */

static int has_class(SEXP x, const char *nm) {
  SEXP cl = Rf_getAttrib(x, R_ClassSymbol);
  if (cl == R_NilValue || TYPEOF(cl) != STRSXP) return 0;
  for (R_xlen_t i = 0; i < Rf_xlength(cl); i++) {
    if (strcmp(CHAR(STRING_ELT(cl, i)), nm) == 0) return 1;
  }
  return 0;
}

/* Converts one R value into a StoolapValue. *keep receives one allocation
 * that must live until the statement has run. Returns 0 when the value has no
 * representation, in which case *why says what is wrong. */
static int marshal(SEXP x, StoolapValue *out, void **keep, const char **why) {
  memset(out, 0, sizeof(*out));
  *keep = NULL;

  if (x == R_NilValue) {
    out->value_type = STOOLAP_TYPE_NULL;
    return 1;
  }

  switch (TYPEOF(x)) {
    case LGLSXP: {
      int v = LOGICAL(x)[0];
      if (v == NA_LOGICAL) {
        out->value_type = STOOLAP_TYPE_NULL;
      } else {
        out->value_type = STOOLAP_TYPE_BOOLEAN;
        out->v.boolean = v ? 1 : 0;
      }
      return 1;
    }
    case INTSXP: {
      int v = INTEGER(x)[0];
      if (v == NA_INTEGER) {
        out->value_type = STOOLAP_TYPE_NULL;
      } else {
        out->value_type = STOOLAP_TYPE_INTEGER;
        out->v.integer = (int64_t) v;
      }
      return 1;
    }
    case REALSXP: {
      double d = REAL(x)[0];
      if (ISNA(d) || ISNAN(d)) {
        out->value_type = STOOLAP_TYPE_NULL;
        return 1;
      }
      if (has_class(x, "integer64")) {
        int64_t v;
        memcpy(&v, &d, sizeof(v));
        if (v == INT64_MIN) {
          /* bit64's NA_integer64_ */
          out->value_type = STOOLAP_TYPE_NULL;
          return 1;
        }
        out->value_type = STOOLAP_TYPE_INTEGER;
        out->v.integer = v;
        return 1;
      }
      if (has_class(x, "Date")) {
        /* A Date counts days since the epoch, not seconds. */
        out->value_type = STOOLAP_TYPE_TIMESTAMP;
        out->v.timestamp_nanos = (int64_t) (d * 86400.0 * 1e9);
        return 1;
      }
      if (has_class(x, "POSIXct")) {
        out->value_type = STOOLAP_TYPE_TIMESTAMP;
        out->v.timestamp_nanos = (int64_t) (d * 1e9);
        return 1;
      }
      out->value_type = STOOLAP_TYPE_FLOAT;
      out->v.float64 = d;
      return 1;
    }
    case STRSXP: {
      SEXP s = STRING_ELT(x, 0);
      if (s == NA_STRING) {
        out->value_type = STOOLAP_TYPE_NULL;
        return 1;
      }
      out->value_type = STOOLAP_TYPE_TEXT;
      out->v.text.ptr = CHAR(s);
      out->v.text.len = (int64_t) LENGTH(s);
      return 1;
    }
    case VECSXP: {
      /* A list parameter holds a numeric vector: a stoolap VECTOR value. */
      SEXP v = VECTOR_ELT(x, 0);
      if (TYPEOF(v) != REALSXP && TYPEOF(v) != INTSXP) {
        *why = "a list parameter must hold a numeric vector";
        return 0;
      }
      R_xlen_t n = Rf_xlength(v);
      float *buf = (float *) malloc((size_t) (n > 0 ? n : 1) * sizeof(float));
      if (buf == NULL) {
        *why = "out of memory";
        return 0;
      }
      for (R_xlen_t i = 0; i < n; i++) {
        double d = TYPEOF(v) == INTSXP ? (double) INTEGER(v)[i] : REAL(v)[i];
        buf[i] = (float) d;
      }
      *keep = buf;
      out->value_type = STOOLAP_TYPE_BLOB;
      out->v.blob.ptr = (const uint8_t *) buf;
      out->v.blob.len = (int64_t) (n * 4);
      return 1;
    }
    default:
      *why = "unsupported parameter type";
      return 0;
  }
}

/* ------------------------------------------------------------------------
 * .Call entry points
 * ------------------------------------------------------------------------ */

SEXP C_stoolap_version(void) {
  const char *v = stoolap_version();
  return Rf_mkString(v == NULL ? "" : v);
}

SEXP C_open(SEXP dsn) {
  const char *d = CHAR(STRING_ELT(dsn, 0));
  StoolapDB *db = NULL;
  int32_t rc;
  if (strcmp(d, "memory://") == 0) {
    /* The memory:// DSN names one shared in-memory database, so every
     * connection that uses it sees the same tables. DBI wants each
     * dbConnect() to be private, which is what this call gives. */
    rc = stoolap_open_in_memory(&db);
  } else {
    rc = stoolap_open(d, &db);
  }
  if (rc != STOOLAP_OK || db == NULL) {
    const char *msg = stoolap_errmsg(NULL);
    Rf_error("cannot open Stoolap database '%s': %s", d,
             (msg != NULL && *msg != '\0') ? msg : "unknown error");
  }
  rst_conn *c = (rst_conn *) calloc(1, sizeof(rst_conn));
  if (c == NULL) {
    stoolap_close(db);
    Rf_error("out of memory");
  }
  c->db = db;
  c->tx = NULL;
  return mk_handle(c, Rf_install("stoolap_connection"), conn_fin);
}

SEXP C_close(SEXP ptr) {
  rst_conn *c = (rst_conn *) R_ExternalPtrAddr(ptr);
  if (c == NULL) return R_NilValue;
  conn_fin(ptr);
  return R_NilValue;
}

SEXP C_is_open(SEXP ptr) {
  rst_conn *c = (rst_conn *) R_ExternalPtrAddr(ptr);
  return Rf_ScalarLogical(c != NULL && c->db != NULL);
}

SEXP C_in_transaction(SEXP ptr) {
  rst_conn *c = (rst_conn *) R_ExternalPtrAddr(ptr);
  return Rf_ScalarLogical(c != NULL && c->tx != NULL);
}

static rst_conn *conn_or_error(SEXP ptr) {
  rst_conn *c = (rst_conn *) R_ExternalPtrAddr(ptr);
  if (c == NULL || c->db == NULL) Rf_error("the connection is closed");
  return c;
}

SEXP C_begin(SEXP ptr, SEXP isolation) {
  rst_conn *c = conn_or_error(ptr);
  if (c->tx != NULL) Rf_error("a transaction is already open");
  StoolapTx *tx = NULL;
  int32_t rc;
  int iso = INTEGER(isolation)[0];
  if (iso == 0) {
    rc = stoolap_begin(c->db, &tx);
  } else {
    rc = stoolap_begin_with_isolation(c->db, iso, &tx);
  }
  if (rc != STOOLAP_OK || tx == NULL) {
    const char *msg = stoolap_errmsg(c->db);
    Rf_error("cannot begin a transaction: %s",
             (msg != NULL && *msg != '\0') ? msg : "unknown error");
  }
  c->tx = tx;
  return R_NilValue;
}

SEXP C_commit(SEXP ptr) {
  rst_conn *c = conn_or_error(ptr);
  if (c->tx == NULL) Rf_error("there is no open transaction");
  StoolapTx *tx = c->tx;
  c->tx = NULL;
  int32_t rc = stoolap_tx_commit(tx);
  if (rc != STOOLAP_OK) {
    const char *msg = stoolap_errmsg(c->db);
    Rf_error("cannot commit: %s",
             (msg != NULL && *msg != '\0') ? msg : "unknown error");
  }
  return R_NilValue;
}

SEXP C_rollback(SEXP ptr) {
  rst_conn *c = conn_or_error(ptr);
  if (c->tx == NULL) Rf_error("there is no open transaction");
  StoolapTx *tx = c->tx;
  c->tx = NULL;
  int32_t rc = stoolap_tx_rollback(tx);
  if (rc != STOOLAP_OK) {
    const char *msg = stoolap_errmsg(c->db);
    Rf_error("cannot roll back: %s",
             (msg != NULL && *msg != '\0') ? msg : "unknown error");
  }
  return R_NilValue;
}

SEXP C_query(SEXP ptr, SEXP sql, SEXP params, SEXP is_statement, SEXP bigint) {
  rst_conn *c = conn_or_error(ptr);
  const char *text = CHAR(STRING_ELT(sql, 0));
  R_xlen_t np = Rf_xlength(params);

  StoolapValue *values = NULL;
  void **keep = NULL;
  if (np > 0) {
    values = (StoolapValue *) calloc((size_t) np, sizeof(StoolapValue));
    keep = (void **) calloc((size_t) np, sizeof(void *));
    if (values == NULL || keep == NULL) {
      free(values);
      free(keep);
      Rf_error("out of memory");
    }
    for (R_xlen_t i = 0; i < np; i++) {
      const char *why = "unsupported parameter";
      if (!marshal(VECTOR_ELT(params, i), &values[i], &keep[i], &why)) {
        for (R_xlen_t k = 0; k < i; k++) free(keep[k]);
        free(values);
        free(keep);
        Rf_error("parameter %d: %s", (int) i + 1, why);
      }
    }
  }

  StoolapRows *rows = NULL;
  int32_t rc;
  int used_tx = 0;
  if (c->tx != NULL) {
    rc = stoolap_tx_query_params(c->tx, text, values, (int32_t) np, &rows);
    used_tx = 1;
    if (rc != STOOLAP_OK) {
      const char *why = stoolap_tx_errmsg(c->tx);
      if (why != NULL &&
          strstr(why, "Only DML statements are supported in transactions") != NULL) {
        /* DDL cannot run inside a transaction. Run it on the connection
         * instead: it takes effect at once and is not rolled back, which is
         * how most engines treat DDL anyway. */
        rows = NULL;
        rc = stoolap_query_params(c->db, text, values, (int32_t) np, &rows);
        used_tx = 0;
      }
    }
  } else {
    rc = stoolap_query_params(c->db, text, values, (int32_t) np, &rows);
  }

  if (rc != STOOLAP_OK || rows == NULL) {
    const char *msg = used_tx ? stoolap_tx_errmsg(c->tx) : stoolap_errmsg(c->db);
    for (R_xlen_t i = 0; i < np; i++) free(keep[i]);
    free(values);
    free(keep);
    Rf_error("%s", (msg != NULL && *msg != '\0') ? msg : "query failed");
  }

  /* fetch_all() consumes the handle, so the count has to be read first. */
  int64_t affected = stoolap_rows_affected(rows);

  uint8_t *buf = NULL;
  int64_t len = 0;
  rc = stoolap_rows_fetch_all(rows, &buf, &len);
  if (rc != STOOLAP_OK || buf == NULL) {
    const char *msg = stoolap_rows_errmsg(rows);
    stoolap_rows_close(rows);
    for (R_xlen_t i = 0; i < np; i++) free(keep[i]);
    free(values);
    free(keep);
    Rf_error("%s", (msg != NULL && *msg != '\0') ? msg : "cannot read the result");
  }
  stoolap_rows_close(rows);

  for (R_xlen_t i = 0; i < np; i++) free(keep[i]);
  free(values);
  free(keep);

  rst_result *r = (rst_result *) calloc(1, sizeof(rst_result));
  if (r == NULL) {
    stoolap_buffer_free(buf, len);
    Rf_error("out of memory");
  }
  r->buf = buf;
  r->buf_len = len;
  r->affected = affected;
  r->is_statement = LOGICAL(is_statement)[0];
  r->bigint = INTEGER(bigint)[0];

  if (!parse_header(r)) {
    result_free(r);
    Rf_error("the Stoolap result buffer is malformed");
  }

  return mk_handle(r, Rf_install("stoolap_result"), result_fin);
}

SEXP C_result_info(SEXP ptr) {
  rst_result *r = (rst_result *) R_ExternalPtrAddr(ptr);
  if (r == NULL) Rf_error("the result has been cleared");
  if (!r->types_ready) scan_types(r);

  const char *nms[7] = { "names", "types", "ncol", "nrows",
                         "affected", "fetched", "is_statement" };

  SEXP out = PROTECT(Rf_allocVector(VECSXP, 7));
  SEXP names = PROTECT(Rf_allocVector(STRSXP, 7));
  SEXP nm = PROTECT(Rf_allocVector(STRSXP, r->ncol));
  SEXP ty = PROTECT(Rf_allocVector(STRSXP, r->ncol));

  for (int j = 0; j < r->ncol; j++) {
    SET_STRING_ELT(nm, j, Rf_mkCharCE(r->names[j], CE_UTF8));
    SET_STRING_ELT(ty, j, Rf_mkCharCE(type_name(r->type[j]), CE_UTF8));
  }

  SET_VECTOR_ELT(out, 0, nm);
  SET_VECTOR_ELT(out, 1, ty);
  SET_VECTOR_ELT(out, 2, Rf_ScalarInteger(r->ncol));
  SET_VECTOR_ELT(out, 3, Rf_ScalarReal((double) r->nrows));
  SET_VECTOR_ELT(out, 4, Rf_ScalarReal((double) r->affected));
  SET_VECTOR_ELT(out, 5, Rf_ScalarReal((double) r->cursor));
  SET_VECTOR_ELT(out, 6, Rf_ScalarLogical(r->is_statement));

  for (int i = 0; i < 7; i++) SET_STRING_ELT(names, i, Rf_mkChar(nms[i]));
  Rf_setAttrib(out, R_NamesSymbol, names);

  UNPROTECT(4);
  return out;
}

SEXP C_fetch(SEXP ptr, SEXP n_sexp) {
  rst_result *r = (rst_result *) R_ExternalPtrAddr(ptr);
  if (r == NULL) Rf_error("the result has been cleared");
  if (r->is_statement) Rf_error("dbFetch() requires a query result");
  if (!r->types_ready) scan_types(r);

  double want_d = REAL(n_sexp)[0];
  int64_t avail = r->nrows - r->cursor;
  int64_t k = avail;
  if (want_d >= 0 && (int64_t) want_d < avail) k = (int64_t) want_d;
  if (k < 0) k = 0;

  const uint8_t *end = r->buf + r->buf_len;
  const uint8_t *p = r->pos;

  SEXP cols = PROTECT(Rf_allocVector(VECSXP, r->ncol));
  SEXP names = PROTECT(Rf_allocVector(STRSXP, r->ncol));
  for (int j = 0; j < r->ncol; j++) {
    /* alloc_column() returns a protected vector; once it is stored in cols,
     * which is protected itself, its own protection can go. */
    SEXP col = alloc_column(r->type[j], (R_xlen_t) k);
    SET_VECTOR_ELT(cols, j, col);
    UNPROTECT(1);
    SET_STRING_ELT(names, j, Rf_mkCharCE(r->names[j], CE_UTF8));
  }
  Rf_setAttrib(cols, R_NamesSymbol, names);

  for (int64_t i = 0; i < k; i++) {
    if ((i & 1023) == 1023) R_CheckUserInterrupt();
    for (int j = 0; j < r->ncol; j++) {
      if (p >= end) break;
      uint8_t tag = *p++;
      int64_t fixed = 0;
      int64_t adv = payload_len(p, end, tag, &fixed);
      if (adv < 0) break;
      const uint8_t *payload = p;
      int64_t len;
      if (fixed >= 0) {
        len = fixed;
        p += fixed;
      } else {
        len = adv - 4;
        payload = p + 4;
        p += adv;
      }
      set_cell(VECTOR_ELT(cols, j), r->type[j], (R_xlen_t) i, payload, tag, len);
    }
  }

  /* Only advance once the rows have been read, so an interrupt mid-chunk
   * leaves the cursor where it was. */
  r->pos = p;
  r->cursor += k;

  Rf_setAttrib(cols, Rf_install("rows"), Rf_ScalarReal((double) k));
  UNPROTECT(2);
  return cols;
}

SEXP C_clear_result(SEXP ptr) {
  rst_result *r = (rst_result *) R_ExternalPtrAddr(ptr);
  if (r == NULL) return R_NilValue;
  result_free(r);
  R_ClearExternalPtr(ptr);
  return R_NilValue;
}

SEXP C_result_valid(SEXP ptr) {
  rst_result *r = (rst_result *) R_ExternalPtrAddr(ptr);
  return Rf_ScalarLogical(r != NULL);
}

/* Appends nrows rows to a table. cols is a list of column vectors, one per
 * placeholder. Inside a transaction the rows go through the open transaction;
 * otherwise one batch insert runs them atomically. */
SEXP C_append(SEXP ptr, SEXP sql, SEXP cols, SEXP nrows_sexp) {
  rst_conn *c = conn_or_error(ptr);
  const char *text = CHAR(STRING_ELT(sql, 0));
  R_xlen_t ncol = Rf_xlength(cols);
  int64_t nrows = (int64_t) REAL(nrows_sexp)[0];
  if (nrows <= 0 || ncol == 0) return Rf_ScalarReal(0);

  size_t total = (size_t) nrows * (size_t) ncol;
  StoolapValue *values = (StoolapValue *) calloc(total, sizeof(StoolapValue));
  void **keep = (void **) calloc(total, sizeof(void *));
  if (values == NULL || keep == NULL) {
    free(values);
    free(keep);
    Rf_error("out of memory");
  }

  SEXP col_class = R_NilValue;
  for (R_xlen_t j = 0; j < ncol; j++) {
    SEXP col = VECTOR_ELT(cols, j);
    col_class = Rf_getAttrib(col, R_ClassSymbol);
    for (int64_t i = 0; i < nrows; i++) {
      size_t slot = (size_t) i * (size_t) ncol + (size_t) j;
      SEXP cell;
      if (TYPEOF(col) == VECSXP) {
        cell = VECTOR_ELT(col, i);
      } else {
        /* An atomic column: hand marshal() a length-one vector that keeps the
         * column's class, so integer64 and POSIXct are recognised. */
        cell = PROTECT(Rf_allocVector(TYPEOF(col), 1));
        switch (TYPEOF(col)) {
          case LGLSXP: LOGICAL(cell)[0] = LOGICAL(col)[i]; break;
          case INTSXP: INTEGER(cell)[0] = INTEGER(col)[i]; break;
          case REALSXP: REAL(cell)[0] = REAL(col)[i]; break;
          case STRSXP: SET_STRING_ELT(cell, 0, STRING_ELT(col, i)); break;
          default: break;
        }
        Rf_setAttrib(cell, R_ClassSymbol, col_class);
        UNPROTECT(1);
      }
      const char *why = "unsupported value";
      if (!marshal(cell, &values[slot], &keep[slot], &why)) {
        for (size_t k = 0; k < slot; k++) free(keep[k]);
        free(values);
        free(keep);
        Rf_error("row %d, column %d: %s", (int) i + 1, (int) j + 1, why);
      }
    }
  }

  StoolapStmt *stmt = NULL;
  int32_t rc = stoolap_prepare(c->db, text, &stmt);
  if (rc != STOOLAP_OK || stmt == NULL) {
    const char *msg = stoolap_errmsg(c->db);
    for (size_t k = 0; k < total; k++) free(keep[k]);
    free(values);
    free(keep);
    Rf_error("%s", (msg != NULL && *msg != '\0') ? msg : "cannot prepare the insert");
  }

  int64_t affected = 0;
  if (c->tx != NULL) {
    for (int64_t i = 0; i < nrows; i++) {
      int64_t one = 0;
      rc = stoolap_tx_stmt_exec(c->tx, stmt,
                                values + (size_t) i * (size_t) ncol,
                                (int32_t) ncol, &one);
      if (rc != STOOLAP_OK) {
        const char *msg = stoolap_tx_errmsg(c->tx);
        stoolap_stmt_finalize(stmt);
        for (size_t k = 0; k < total; k++) free(keep[k]);
        free(values);
        free(keep);
        Rf_error("%s", (msg != NULL && *msg != '\0') ? msg : "insert failed");
      }
      affected += one;
    }
  } else {
    rc = stoolap_stmt_exec_batch(c->db, stmt, values, (int32_t) ncol,
                                 (int32_t) nrows, &affected);
    if (rc != STOOLAP_OK) {
      const char *msg = stoolap_errmsg(c->db);
      stoolap_stmt_finalize(stmt);
      for (size_t k = 0; k < total; k++) free(keep[k]);
      free(values);
      free(keep);
      Rf_error("%s", (msg != NULL && *msg != '\0') ? msg : "insert failed");
    }
  }

  stoolap_stmt_finalize(stmt);
  for (size_t k = 0; k < total; k++) free(keep[k]);
  free(values);
  free(keep);
  return Rf_ScalarReal((double) affected);
}
