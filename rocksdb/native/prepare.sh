#!/usr/bin/env bash
# Builds RocksDB, lz4 and rocksdb.cc with the compiler of $CC, and writes the arguments that link them into the library
# of the module in .native-prebuilt/link. It needs cmake, and agentica_native.h in .native-prebuilt/plan. It is in
# native/ so that another flag gives another source key.
set -euo pipefail
cd "$(dirname "$0")/.."

while read -r name commit _; do
  [ -e "third_party/$name/.git" ] || git submodule update --init --depth 1 "third_party/$name"
  found=$(git -C "third_party/$name" rev-parse HEAD)
  [ "$found" = "$commit" ] || { echo "third_party/$name is at $found, native/third_party.txt says $commit" >&2; exit 1; }
done < native/third_party.txt

out=.native-prebuilt/static
mkdir -p "$out"
flags="-g0 -fvisibility=hidden -ffunction-sections -fdata-sections"
generator="Unix Makefiles"
case $(uname -s) in
  Linux)
    cxx=${CC/zig cc/zig c++}
    [ "$cxx" != "$CC" ] || cxx=c++
    echo '{ global: agentica_native_init; local: *; };' > "$out/exports"
    link="-lc++ -Wl,--gc-sections -Wl,--version-script=$out/exports"
    [ "$cxx" != c++ ] || link=${link/-lc++/-lstdc++}
    ;;
  Darwin)
    cxx=c++
    link="-lc++ -Wl,-dead_strip -Wl,-exported_symbol,_agentica_native_init"
    ;;
  *)
    cxx=g++
    generator=Ninja
    link="-static -lstdc++ -lrpcrt4 -lshlwapi -Wl,--gc-sections -Wl,--exclude-all-symbols"
    ;;
esac

for file in lz4 lz4hc; do
  $CC -O3 -fPIC $flags -c "third_party/lz4/lib/$file.c" -o "$out/$file.o"
done

CC=$CC CXX=$cxx cmake -G "$generator" -S third_party/rocksdb -B "$out/rocksdb" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_CXX_FLAGS="$flags" -DPORTABLE=1 \
  -DWITH_LZ4=ON -Dlz4_INCLUDE_DIRS="$PWD/third_party/lz4/lib" -Dlz4_LIBRARIES=lz4 \
  -DWITH_WINDOWS_UTF8_FILENAMES=ON -DROCKSDB_BUILD_SHARED=OFF -DFAIL_ON_WARNINGS=OFF -DWITH_LIBURING=OFF \
  -DWITH_GFLAGS=OFF -DWITH_TESTS=OFF -DWITH_ALL_TESTS=OFF -DWITH_TOOLS=OFF -DWITH_CORE_TOOLS=OFF \
  -DWITH_BENCHMARK_TOOLS=OFF -DWITH_TRACE_TOOLS=OFF
cmake --build "$out/rocksdb" --target rocksdb --parallel "${JOBS:-$(getconf _NPROCESSORS_ONLN)}"

$cxx -std=c++20 -O2 -fPIC $flags -Wall -Wextra -I.native-prebuilt/plan -Ithird_party/rocksdb/include \
  -c native/rocksdb.cc -o "$out/module.o"
echo "$out/module.o $out/rocksdb/librocksdb.a $out/lz4.o $out/lz4hc.o $link" > .native-prebuilt/link
