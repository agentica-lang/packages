# Licences of the prebuilt library

`librocksdb-*`, which `agentica install` downloads, holds:

| Part | Licence |
|---|---|
| [RocksDB](https://github.com/facebook/rocksdb) 11.8.1 | Apache-2.0 or GPL-2.0, taken here under [Apache-2.0](Apache-2.0.txt); parts from LevelDB under [BSD-3-Clause](leveldb.txt) |
| [LZ4](https://github.com/lz4/lz4) 1.10.0 | [BSD-2-Clause](lz4.txt) |
| [xxHash](https://github.com/Cyan4973/xxHash), inside RocksDB | [BSD-2-Clause](xxhash.txt) |
| LLVM libc++, libc++abi and libunwind (Linux) | [Apache-2.0 with the LLVM exception](llvm.txt) |
| The compiler support of [Zig](https://ziglang.org), `compiler_rt` (Linux) | [MIT](compiler_rt.txt) |
| The C++ library and support library of GCC (Windows) | GPL-3.0 with the [GCC Runtime Library Exception](https://www.gnu.org/licenses/gcc-exception-3.1.html), which lets a program that GCC compiled hold them |
| The runtime of [mingw-w64](https://www.mingw-w64.org) and its winpthreads (Windows) | [its notices](mingw-w64.txt), and [MIT and BSD-3-Clause](winpthreads.txt) |
| The module itself | MIT, the licence of this repository |

The sources of RocksDB also have the lock tree of PerconaFT (`range_tree/`), which nothing here calls: it is not in the library.
