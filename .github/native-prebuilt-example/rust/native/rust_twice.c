/* C shim for the Rust staticlib example of native-prebuilt.yml. */
#include <stdint.h>
#include "agentica_native.h"

int64_t rust_twice_calc(int64_t n);

static an_term twice(an_env *env, int argc, const an_term *argv) {
  int64_t n;
  (void)argc;
  if (!an_get_int(env, argv[0], &n)) return an_badarg(env, 0);
  return an_int(env, rust_twice_calc(n));
}

static const an_function functions[] = {
  {"twice", "(Int) -> Int", twice, AN_SHORT},
};

AN_MODULE("rust_twice", functions, NULL)
