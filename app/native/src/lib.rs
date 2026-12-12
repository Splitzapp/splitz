//! The Splitz app's native library: zeconnect's task-level API and HTTPS
//! over Tor, in one cdylib/staticlib with one set of uniffi symbols.
//!
//! `zeconnect_ffi` is linked as an rlib. Its scaffolding (the
//! `uniffi_zeconnect_ffi_*` functions and `UNIFFI_META_*` metadata) is kept
//! in this library by `uniffi_reexport_scaffolding!`, which defines an
//! exported function that references the dependency; library-mode binding
//! generation then finds both crates' components in this one library.

uniffi::setup_scaffolding!();
zeconnect_ffi::uniffi_reexport_scaffolding!();

pub mod tor;
