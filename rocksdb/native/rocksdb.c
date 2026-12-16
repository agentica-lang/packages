/* The module is the Rust staticlib of native/rust; the prebuilt workflow links it with -DROCKSDB_RUST. A build table
   takes C sources only, so this reference pulls the entry point out of the archive. */
#ifndef ROCKSDB_RUST
#error "rocksdb has a prebuilt library for linux-x86_64 only: run `agentica install` there, or see its docs to build one"
#endif

#include "agentica_native.h"

extern const an_module *agentica_native_init(const an_api *api);
const an_module *(*const rocksdb_entry)(const an_api *) = agentica_native_init;
