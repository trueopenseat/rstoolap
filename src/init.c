#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>

extern SEXP C_stoolap_version(void);
extern SEXP C_open(SEXP);
extern SEXP C_close(SEXP);
extern SEXP C_is_open(SEXP);
extern SEXP C_in_transaction(SEXP);
extern SEXP C_begin(SEXP, SEXP);
extern SEXP C_commit(SEXP);
extern SEXP C_rollback(SEXP);
extern SEXP C_query(SEXP, SEXP, SEXP, SEXP, SEXP);
extern SEXP C_result_info(SEXP);
extern SEXP C_fetch(SEXP, SEXP);
extern SEXP C_clear_result(SEXP);
extern SEXP C_result_valid(SEXP);
extern SEXP C_append(SEXP, SEXP, SEXP, SEXP);

static const R_CallMethodDef CallEntries[] = {
  { "C_stoolap_version", (DL_FUNC) &C_stoolap_version, 0 },
  { "C_open",            (DL_FUNC) &C_open,            1 },
  { "C_close",           (DL_FUNC) &C_close,           1 },
  { "C_is_open",         (DL_FUNC) &C_is_open,         1 },
  { "C_in_transaction",  (DL_FUNC) &C_in_transaction,  1 },
  { "C_begin",           (DL_FUNC) &C_begin,           2 },
  { "C_commit",          (DL_FUNC) &C_commit,          1 },
  { "C_rollback",        (DL_FUNC) &C_rollback,        1 },
  { "C_query",           (DL_FUNC) &C_query,           5 },
  { "C_result_info",     (DL_FUNC) &C_result_info,     1 },
  { "C_fetch",           (DL_FUNC) &C_fetch,           2 },
  { "C_clear_result",    (DL_FUNC) &C_clear_result,    1 },
  { "C_result_valid",    (DL_FUNC) &C_result_valid,    1 },
  { "C_append",          (DL_FUNC) &C_append,          4 },
  { NULL, NULL, 0 }
};

void R_init_rstoolap(DllInfo *dll) {
  R_registerRoutines(dll, NULL, CallEntries, NULL, NULL);
  R_useDynamicSymbols(dll, FALSE);
  R_forceSymbols(dll, TRUE);
}
