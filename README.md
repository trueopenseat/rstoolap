# rstoolap

A [DBI](https://dbi.r-dbi.org) backend for
[Stoolap](https://stoolap.io), an embedded SQL database written in Rust.

Stoolap gives you multi-version concurrency control, indexes, a columnar store
and window functions in a single library with no server to run. `rstoolap`
makes it reachable from R the same way `RSQLite` makes SQLite reachable: a
driver, a connection, results, and the DBI verbs you already know.

The engine is vendored as Rust source and compiled when the package is
installed, so there is no system library to install and nothing to download at
install time.

## Installation

You need a Rust toolchain (1.89 or newer) on the machine that installs the
package:

```sh
# from GitHub
remotes::install_github("trueopenseat/rstoolap")
```

## Usage

```r
library(DBI)
library(rstoolap)

con <- dbConnect(Stoolap())              # in memory
dbWriteTable(con, "mtcars", mtcars)

dbGetQuery(con, "SELECT cyl, AVG(mpg) AS mpg FROM mtcars GROUP BY cyl")

dbDisconnect(con)
```

A file-backed database is a path:

```r
con <- dbConnect(Stoolap(), "example.db", sync_mode = "full")
```

## dbplyr

`dbplyr` recognises the connection and translates dplyr verbs to SQL:

```r
library(dplyr)

tbl(con, "mtcars") %>%
  filter(cyl == 4) %>%
  group_by(gear) %>%
  summarise(n = n(), mpg = mean(mpg)) %>%
  collect()
```

`compute()` creates a real table, because Stoolap has no temporary tables.

## Types

Stoolap stores eight types. The package maps them to R as follows.

| Stoolap     | R                                    |
|-------------|--------------------------------------|
| `BOOLEAN`   | `logical`                            |
| `INTEGER`   | `integer`, or `integer64` when the value does not fit in 32 bits |
| `FLOAT`     | `double`                             |
| `TEXT`      | `character`                          |
| `JSON`      | `character`                          |
| `TIMESTAMP` | `POSIXct` in UTC                     |
| `VECTOR`    | a list column of `double` vectors    |
| `NULL`      | `NA` of the column's type            |

An `INTEGER` that does not fit in 32 bits follows `dbConnect(bigint = )`:
\`"integer64"\` (the default), \`"numeric"\` or \`"character"\`.

Stoolap reports the type of every cell rather than of every column. When one
column holds more than one type, the package widens the column to a type that
can hold all of them: logical, then integer, then `integer64`, then double,
then character.

## Notes and limits

- A result set is read from the engine in one go when the statement is sent,
  so `dbFetch()` never touches the database again.
- `dbBind()` is not supported; pass `params` to `dbSendQuery()` or
  `dbGetQuery()`.
- Stoolap has no schemas and no temporary tables. `Id()` objects are reduced
  to their last component.
- There is no binary column type. Store binary data as `TEXT` or `JSON`.
- Nested transactions are not supported.

## Vendored sources

`src/rust` holds the Stoolap engine and its dependencies as Rust source, so
that installing needs neither a network connection nor a system library. The
tree is a `cargo vendor` snapshot that `tools/vendor-rust.py` prunes: crates
that are only reachable through dev-dependencies, or through targets R is never
built for (wasm, wasi, uefi, haiku, android and the like), are dropped, together
with their tests, benches, examples and documentation, and with the parts of
`windows-sys` that nothing asks for. Every vendored crate keeps its own licence
file.

Cargo needs two kinds of hidden file that a package tarball should not carry: a
`.cargo/config.toml` that points crates.io at `src/rust/vendor`, and one
`.cargo-checksum.json` per vendored crate. `./configure` writes both when the
package is installed, from `src/rust/vendor-checksums.txt`, and `./cleanup`
removes them again.

## Licence

`rstoolap` is licensed under the Apache License (>= 2.0), the licence of
Stoolap itself.

The vendored engine is Copyright 2025 Stoolap Contributors and is distributed
under the Apache License, Version 2.0; its licence text ships with the vendored
sources under `src/rust`.
