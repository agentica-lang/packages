/* The module of threads.agc, on the header that native-gen makes from it. It asks the operating system, not the VM,
   whether a call runs on the first thread of the process. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#define THREADS_NATIVE_IMPLEMENTATION
#include "threads_native.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

#ifdef __linux__
#include <sys/syscall.h>
static bool first_thread(void) { return syscall(SYS_gettid) == (long)getpid(); }
#else
static bool first_thread(void) { return pthread_main_np() != 0; }
#endif

struct threads_Window_state {
  int64_t id;
};

static atomic_int first_frees, other_frees;
static void window_free(void *state) {
  (void)state;
  atomic_fetch_add(first_thread() ? &first_frees : &other_frees, 1);
}
#define THREADS_Window_FREE window_free

an_term threads_short_first_p(an_env *env) { return an_bool(env, first_thread()); }
an_term threads_pool_first_p(an_env *env) { return an_bool(env, first_thread()); }
an_term threads_ui_first_p(an_env *env) { return an_bool(env, first_thread()); }

an_term threads_ui_title(an_env *env, int64_t id) {
  if (id < 0) return an_error(env, "no title", 8);
  char text[32];
  int n = snprintf(text, sizeof text, "window %d", (int)id);
  return threads_result_String_ok(env, (ng_str){text, (size_t)n});
}

static an_term new_window(an_env *env, int64_t id) {
  an_term out;
  struct threads_Window_state *window = threads_Window_new(env, &out);
  if (window) window->id = id;
  return out;
}

an_term threads_pool_window(an_env *env, int64_t id) { return new_window(env, id); }

an_term threads_ui_window(an_env *env, int64_t id) {
  if (id < 0) return an_raise(env, "no window");
  return new_window(env, id);
}

an_term threads_ui_window_id(an_env *env, struct threads_Window_state *window) { return an_int(env, window->id); }

an_term threads_ui_frees(an_env *env) {
  threads_list_Int_builder frees;
  threads_list_Int_begin(env, &frees, 2);
  threads_list_Int_push(env, &frees, atomic_load(&first_frees));
  threads_list_Int_push(env, &frees, atomic_load(&other_frees));
  return threads_list_Int_end(env, &frees);
}

THREADS_NATIVE_MODULE(NULL)
