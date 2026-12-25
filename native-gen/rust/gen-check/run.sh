#!/bin/sh
# Makes the Rust file of the fixtures stats, shapes, kinds, shapes2 and threads with native-gen (then --check passes on
# it), builds a module on each (one cargo feature per module, as each exports agentica_native_init), lints it, and runs
# the fixture's program on it against the real VM: its output must be the one in expected/. --lang rust refuses a
# `@fresh` function, so each runs on a copy without those lines. Needs cargo and agentica on PATH.
set -eu
cd "$(dirname "$0")"
fixtures=../../specs/fixtures
for name in stats shapes kinds shapes2 threads; do
  run="target/run/$name"
  mkdir -p "$run/native"
  sed '/^ *## @fresh$/d' "$fixtures/$name/$name.agc" > "$run/$name.agc"
  agentica ../../cli.agc "$run/$name.agc" --lang rust --output "src/${name}_native.rs"
  agentica ../../cli.agc "$run/$name.agc" --lang rust --output "src/${name}_native.rs" --check
  cargo clippy --quiet --features "$name" -- -D warnings
  cargo build --release --quiet --features "$name"
  cp "target/release/libgen_check.so" "$run/native/lib$name.so"
  printf 'name = "%s"\n\n[native.%s]\nlinux = { file = "native/lib%s.so" }\n' "$name" "$name" "$name" > "$run/agentica.toml"
  status=0
  AGENTICA_GC_HEAP=0 agentica "$run/$name.agc" > "$run/out.txt" 2> "$run/err.txt" || status=$?
  diff -u "expected/$name.txt" "$run/out.txt"
  # The last call of threads.agc fails, in its main def.
  if [ "$name" = threads ]; then
    [ "$status" -eq 1 ] && grep -q 'ui_window: no window' "$run/err.txt"
  else
    [ "$status" -eq 0 ]
  fi || { cat "$run/err.txt" >&2; exit 1; }
done
echo "gen-check: ok"
