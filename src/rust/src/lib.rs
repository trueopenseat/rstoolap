//! C ABI shim for the rstoolap R package.
//!
//! The R package links this crate as a static library and calls the Stoolap C
//! API from C. Nothing is added here: re-exporting the engine's FFI module is
//! enough to pull its `#[no_mangle]` entry points into the archive.

pub use stoolap::ffi::*;
