#!/usr/bin/env bash
# Builds RocksDB and lz4 from the submodules and the C++ side of the module, with the compiler of $CC, and writes in
# .native-prebuilt/link what the library is linked with. The prebuilt workflow runs it in the folder of the package.
# It is in native/ so that another flag is another source key.
set -euo pipefail
cd "$(dirname "$0")/.."

out=.native-prebuilt/static
case $CC in
  *"zig cc"*) cxx=${CC/zig cc/zig c++} ;;
  gcc) cxx=g++ ;;
  *) cxx=c++ ;;
esac

while read -r name commit _; do
  [ -e "third_party/$name/.git" ] || git submodule update --init --depth 1 "third_party/$name"
  found=$(git -C "third_party/$name" rev-parse HEAD)
  [ "$found" = "$commit" ] || { echo "third_party/$name is at $found, native/third_party.txt says $commit" >&2; exit 1; }
done < native/third_party.txt

flags="-ffunction-sections -fdata-sections -fvisibility=hidden"
mkdir -p "$out"
for file in lz4 lz4hc; do
  $CC -O3 -fPIC $flags -c "third_party/lz4/lib/$file.c" -o "$out/$file.o"
done
ar rcs "$out/liblz4.a" "$out/lz4.o" "$out/lz4hc.o"

CC=$CC CXX=$cxx cmake -S third_party/rocksdb -B "$out/rocksdb" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_CXX_FLAGS="$flags" -DPORTABLE=1 \
  -DWITH_LZ4=ON -Dlz4_INCLUDE_DIRS="$PWD/third_party/lz4/lib" -Dlz4_LIBRARIES="$PWD/$out/liblz4.a" \
  -DROCKSDB_BUILD_SHARED=OFF -DFAIL_ON_WARNINGS=OFF -DWITH_LIBURING=OFF -DWITH_GFLAGS=OFF -DWITH_TESTS=OFF \
  -DWITH_ALL_TESTS=OFF -DWITH_TOOLS=OFF -DWITH_CORE_TOOLS=OFF -DWITH_BENCHMARK_TOOLS=OFF -DWITH_TRACE_TOOLS=OFF
cmake --build "$out/rocksdb" --target rocksdb --parallel "${JOBS:-4}"
