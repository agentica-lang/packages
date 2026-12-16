# Licences of the prebuilt library

`librocksdb-*.so`, which `agentica install` downloads, holds:

| Part | Licence |
|---|---|
| [RocksDB](https://github.com/facebook/rocksdb) 11.8.1 | Apache-2.0 or GPL-2.0, taken here under [Apache-2.0](Apache-2.0.txt); parts from LevelDB under [BSD-3-Clause](leveldb.txt) |
| [LZ4](https://github.com/lz4/lz4) 1.10.0 | [BSD-2-Clause](lz4.txt) |
| [xxHash](https://github.com/Cyan4973/xxHash), inside RocksDB | [BSD-2-Clause](xxhash.txt) |
| The crates [`rocksdb`](https://crates.io/crates/rocksdb) 0.25.0 and `librocksdb-sys` 0.19.0 | [Apache-2.0](Apache-2.0.txt); `librocksdb-sys` also MIT or BSD-3-Clause |
| The Rust standard library and the crate `libc` | MIT or [Apache-2.0](Apache-2.0.txt) |
| LLVM libc++, libc++abi and libunwind | [Apache-2.0 with the LLVM exception](llvm.txt) |
| The compiler support of [Zig](https://ziglang.org), `compiler_rt` | [MIT](compiler_rt.txt) |
| `agentica-native`, the module itself | MIT, the licence of this repository |

The sources of RocksDB also have the lock tree of PerconaFT (`range_tree/`), which the crate does not compile: it is not in the library.
