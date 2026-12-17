/* The module is native/rocksdb.cc, which the prebuilt workflow compiles and links with -DROCKSDB_LINKED: a build table
   takes C sources only. */
#ifndef ROCKSDB_LINKED
#error "rocksdb has no prebuilt library for this system: run `agentica install` on one that has, or see its docs"
#endif
