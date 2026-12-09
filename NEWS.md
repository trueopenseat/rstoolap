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

* The vendored tree is pruned for distribution: crates that only dev-dependencies
  or targets R is never built for could reach are gone, as are tests, benches,
  examples and documentation. `./configure` recreates the cargo metadata that a
  source tarball must not carry.
