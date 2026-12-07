# rstoolap 0.1.0

* First release.

* A DBI backend for the Stoolap embedded SQL database: `Stoolap()`,
  `dbConnect()`, in-memory and file databases, queries, statements,
  parameters, transactions, table introspection, and reading and writing
  data frames.

* `dbplyr` support: the connection reports edition 2, translates dplyr verbs
  with the standard SQL translation, and overrides the date-part functions and
  `compute()` for what Stoolap does differently.

* The Stoolap engine is vendored as Rust source under `src/rust` and built at
  install time.
