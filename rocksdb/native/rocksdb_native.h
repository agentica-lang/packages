/* The C side of `extern module "rocksdb"` in native.agc, made by native-gen.
   Do not edit it: change the .agc and make it again. */
#ifndef ROCKSDB_NATIVE_H
#define ROCKSDB_NATIVE_H

#include "agentica_native.h"

#if AN_API_MAJOR != 1
#error "rocksdb_native.h needs version 1 of the native API (agentica_native.h)"
#endif
#if AN_API_MINOR < 2
#error "rocksdb_native.h needs version 1.2 or later of the native API (agentica_native.h)"
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* A String or Bytes argument, borrowed for the call: copy it to keep it. String data is UTF-8 with no NUL at its
   end. Every header of this version of native-gen has these two, so one file can include several. */
#ifndef NATIVE_GEN_SLICES_1
#define NATIVE_GEN_SLICES_1
typedef struct {
  const char *data;
  size_t len;
} ng_str;
typedef struct {
  const uint8_t *data;
  size_t len;
} ng_buf;
#endif

/* The rows of the type table: the TYPE of an_struct, an_enum and their getters. */
enum { ROCKSDB_TYPE_Write = 0, ROCKSDB_TYPE_Entry = 1 };

/* The variants of Write, in declared order: the tag of its C value. */
typedef enum { ROCKSDB_Write_Put = 0, ROCKSDB_Write_Delete = 1 } rocksdb_Write_tag;

/* The fields of Entry, in declared order. */
enum { ROCKSDB_Entry_key = 0, ROCKSDB_Entry_value = 1 };

/* The rows of the resource table: the TYPE of an_resource_new and an_get_resource. */
enum { ROCKSDB_RESOURCE_Db = 0 };

/* Define it, and ROCKSDB_Db_FREE (a void (*)(void *state), or NULL), before ROCKSDB_NATIVE_MODULE.
   A parameter of this type is its state. _new makes one, with zeroed state. _get gives the state of a term
   that is an argument of this call, and NULL for any other, one made by _new in the same call included. The
   state is valid until the call returns: do not keep the pointer. */
struct rocksdb_Db_state;
static inline struct rocksdb_Db_state *rocksdb_Db_new(an_env *env, an_term *out) {
  return (struct rocksdb_Db_state *)an_resource_new(env, ROCKSDB_RESOURCE_Db, out);
}
static inline struct rocksdb_Db_state *rocksdb_Db_get(an_env *env, an_term t) {
  void *state;
  return an_get_resource(env, t, ROCKSDB_RESOURCE_Db, &state) ? (struct rocksdb_Db_state *)state : NULL;
}

/* The structs and enums as C values. A String or Bytes in them is borrowed, a term lasts for the call: keep them
   in C locals. _get reads a term into OUT; false when it is not one, and then the call has failed with the path of
   the first bad part. A function whose signature does not reach the type reads none ("Point: expected Point").
   _make and the constructors (one per variant) make a term. */

typedef struct {
  rocksdb_Write_tag tag;
  union {
    struct {
      ng_buf _0;
      ng_buf _1;
    } Put;
    struct {
      ng_buf _0;
    } Delete;
  } as;
} rocksdb_Write;
bool rocksdb_Write_get(an_env *env, an_term t, rocksdb_Write *out);

typedef struct {
  ng_buf key;
  ng_buf value;
} rocksdb_Entry;
an_term rocksdb_Entry_make(an_env *env, const rocksdb_Entry *value);

/* The Lists, Maps, Optionals and Results. A List or Map that is read is a cursor: _next gives 1 for an item, 0 at
   the end, and -1 when the item does not decode: the call has then failed with the path of the item in its own
   List or Map (an item of a List or Map read from another has the path from the inner one, `List[Float].1`),
   after `argument N: ` when the cursor came from an argument (`argument` is then N; it is 0 after _open), and
   every later _next gives -1 too, as after a failed _open. A builder makes one: _begin, then _push (_put for a
   Map), then _end. Cursors and builders hold terms: keep them in C locals, for this call only. An Optional or
   Result that is read is a struct, whose value is zero when there is none and whose error is borrowed as a String
   argument is; _get reads one held as a term. One that is made has _some or _ok (an_none and an_error make the
   others). */

typedef struct {
  an_term term;
  an_list_cursor cursor;
  size_t len;
  size_t at;
  bool failed;
  int argument; /* 1 + the index of the argument of the call it was opened for, or 0 (_open) */
} rocksdb_list_Write;
bool rocksdb_list_Write_open(an_env *env, an_term t, rocksdb_list_Write *out);
int rocksdb_list_Write_next(an_env *env, rocksdb_list_Write *list, rocksdb_Write *out);

typedef struct {
  bool some;
  ng_buf value;
} rocksdb_optional_Bytes;
bool rocksdb_optional_Bytes_get(an_env *env, an_term t, rocksdb_optional_Bytes *out);

an_term rocksdb_result_Db_ok(an_env *env, an_term value);

an_term rocksdb_result_Void_ok(an_env *env, an_term value);

an_term rocksdb_optional_Bytes_some(an_env *env, ng_buf value);

an_term rocksdb_result_optional_Bytes_ok(an_env *env, an_term value);

typedef struct {
  an_list_builder builder;
} rocksdb_list_Entry_builder;
void rocksdb_list_Entry_begin(an_env *env, rocksdb_list_Entry_builder *b, size_t hint);
void rocksdb_list_Entry_push(an_env *env, rocksdb_list_Entry_builder *b, rocksdb_Entry value);
an_term rocksdb_list_Entry_end(an_env *env, rocksdb_list_Entry_builder *b);

an_term rocksdb_result_list_Entry_ok(an_env *env, an_term value);

an_term rocksdb_open(an_env *env, ng_str path);

an_term rocksdb_close(an_env *env, struct rocksdb_Db_state *db);

an_term rocksdb_get(an_env *env, struct rocksdb_Db_state *db, ng_buf key);

an_term rocksdb_write(an_env *env, struct rocksdb_Db_state *db, rocksdb_list_Write writes, bool sync);

an_term rocksdb_scan(an_env *env, struct rocksdb_Db_state *db, ng_buf prefix, rocksdb_optional_Bytes after, int64_t limit);

an_term rocksdb_checkpoint(an_env *env, struct rocksdb_Db_state *db, ng_str path);

#ifdef __cplusplus
}
#endif

#endif

/* Outside the include guard, so a file that included the header before it defined the switch still gets this
   part; its own guard keeps it to one copy. */
#if defined(ROCKSDB_NATIVE_IMPLEMENTATION) && !defined(ROCKSDB_NATIVE_IMPLEMENTATION_DONE)
#define ROCKSDB_NATIVE_IMPLEMENTATION_DONE
/* Declared with C linkage, so a module built as C++ exports it under its C name. */
#ifdef __cplusplus
extern "C" {
#endif
AN_EXPORT const an_module *agentica_native_init(const an_api *api);
#ifdef __cplusplus
}
#endif

#ifndef NATIVE_GEN_FAIL_1
#define NATIVE_GEN_FAIL_1
#include <stdio.h>
#include <string.h>

/* Where a decode failed: the path from the outer value in, and the type that was expected there. */
typedef struct {
  char path[192];
  size_t len;
  bool cut;
  const char *expected;
} ng_fail;

static inline bool ng_expected(ng_fail *fail, const char *expected) {
  fail->path[0] = '\0';
  fail->len = 0;
  fail->cut = false;
  fail->expected = expected;
  return false;
}

/* Puts SEGMENT in front of the path. The first one that does not fit becomes "..." and ends the path, which
   keeps its inner part. */
static inline bool ng_at(ng_fail *fail, const char *segment) {
  size_t n = strlen(segment), dot = fail->len > 0 ? 1 : 0;
  if (fail->cut) return false;
  if (n + dot + fail->len >= sizeof fail->path) {
    fail->cut = true;
    segment = "...";
    n = 3;
    if (n + dot + fail->len >= sizeof fail->path) return false;
  }
  memmove(fail->path + n + dot, fail->path, fail->len + 1);
  memcpy(fail->path, segment, n);
  if (dot) fail->path[n] = '.';
  fail->len += n + dot;
  return false;
}

static inline bool ng_leaf(ng_fail *fail, const char *expected, const char *segment) {
  ng_expected(fail, expected);
  return ng_at(fail, segment);
}

/* Fails the call with "WHERE TYPE.PATH: expected X". */
static inline bool ng_raise(an_env *env, const char *where, const char *type, ng_fail *fail) {
  char message[256];
  ng_at(fail, type);
  snprintf(message, sizeof message, "%s%s: expected %s", where, fail->path, fail->expected);
  an_raise(env, message);
  return false;
}

/* Fails the call at item INDEX (and PART of it, "key" or "value", or NULL) of a List or Map; -1 for _next. */
static inline int ng_fail_item(an_env *env, ng_fail *fail, const char *type, size_t index, const char *part) {
  char segment[48];
  if (part)
    snprintf(segment, sizeof segment, "%zu.%s", index, part);
  else
    snprintf(segment, sizeof segment, "%zu", index);
  ng_at(fail, segment);
  ng_raise(env, "", type, fail);
  return -1;
}

static inline an_term ng_fail_argument(an_env *env, ng_fail *fail, const char *type, int index) {
  char where[32];
  snprintf(where, sizeof where, "argument %d: ", index + 1);
  ng_raise(env, where, type, fail);
  return an_void(env);
}
#endif

/* A block of its own: the block above is the same in every header since 0.1.0, so a file that includes an older
   header first keeps that copy, and this one still comes in. */
#ifndef NATIVE_GEN_FAIL_ITEM_2
#define NATIVE_GEN_FAIL_ITEM_2
/* As ng_fail_item, with the "argument N: " prefix when ARGUMENT (1 + the index of the argument the cursor was
   opened for) is not 0. */
static inline int ng_fail_cursor_item(an_env *env, ng_fail *fail, const char *type, int argument, size_t index,
                                      const char *part) {
  char segment[48];
  char where[32] = "";
  if (part)
    snprintf(segment, sizeof segment, "%zu.%s", index, part);
  else
    snprintf(segment, sizeof segment, "%zu", index);
  if (argument) snprintf(where, sizeof where, "argument %d: ", argument);
  ng_at(fail, segment);
  ng_raise(env, where, type, fail);
  return -1;
}
#endif

static bool rocksdb_native_get_Write(an_env *env, an_term t, rocksdb_Write *out, ng_fail *fail) {
  uint32_t variant;
  an_term x;
  if (!an_get_variant(env, t, ROCKSDB_TYPE_Write, &variant)) return ng_expected(fail, "Write");
  out->tag = (rocksdb_Write_tag)variant;
  switch (out->tag) {
    case ROCKSDB_Write_Put:
      if (!an_get_payload(env, t, ROCKSDB_TYPE_Write, 0, &x)) return ng_expected(fail, "Write");
      if (!an_get_bytes(env, x, &out->as.Put._0.data, &out->as.Put._0.len)) return ng_leaf(fail, "Bytes", "Put.0");
      if (!an_get_payload(env, t, ROCKSDB_TYPE_Write, 1, &x)) return ng_expected(fail, "Write");
      if (!an_get_bytes(env, x, &out->as.Put._1.data, &out->as.Put._1.len)) return ng_leaf(fail, "Bytes", "Put.1");
      return true;
    case ROCKSDB_Write_Delete:
      if (!an_get_payload(env, t, ROCKSDB_TYPE_Write, 0, &x)) return ng_expected(fail, "Write");
      if (!an_get_bytes(env, x, &out->as.Delete._0.data, &out->as.Delete._0.len)) return ng_leaf(fail, "Bytes", "Delete.0");
      return true;
  }
  return ng_expected(fail, "Write");
}

bool rocksdb_Write_get(an_env *env, an_term t, rocksdb_Write *out) {
  ng_fail fail;
  return rocksdb_native_get_Write(env, t, out, &fail) || ng_raise(env, "", "Write", &fail);
}

an_term rocksdb_Entry_make(an_env *env, const rocksdb_Entry *value) {
  an_term fields[2];
  fields[0] = an_bytes(env, value->key.data, value->key.len);
  fields[1] = an_bytes(env, value->value.data, value->value.len);
  return an_struct(env, ROCKSDB_TYPE_Entry, fields);
}

static bool rocksdb_native_item_Write(an_env *env, an_term x, rocksdb_Write *out, ng_fail *fail) {
  return rocksdb_native_get_Write(env, x, &(*out), fail);
}

static bool rocksdb_native_open_list_Write(an_env *env, an_term t, rocksdb_list_Write *out, ng_fail *fail) {
  memset(out, 0, sizeof *out);
  out->term = t;
  if (an_list_cursor_begin(env, t, &out->cursor, &out->len)) return true;
  out->failed = true;
  return ng_expected(fail, "List[Write]");
}

bool rocksdb_list_Write_open(an_env *env, an_term t, rocksdb_list_Write *out) {
  ng_fail fail;
  return rocksdb_native_open_list_Write(env, t, out, &fail) || ng_raise(env, "", "List[Write]", &fail);
}

int rocksdb_list_Write_next(an_env *env, rocksdb_list_Write *list, rocksdb_Write *out) {
  an_term x;
  ng_fail fail;
  size_t at = list->at;
  if (list->failed) return -1;
  if (!an_list_next(env, &list->cursor, &x)) return 0;
  list->at++;
  if (rocksdb_native_item_Write(env, x, out, &fail)) return 1;
  list->failed = true;
  return ng_fail_cursor_item(env, &fail, "List[Write]", list->argument, at, NULL);
}

static bool rocksdb_native_item_Bytes(an_env *env, an_term x, ng_buf *out, ng_fail *fail) {
  return an_get_bytes(env, x, &(*out).data, &(*out).len) || ng_expected(fail, "Bytes");
}

static bool rocksdb_native_get_optional_Bytes(an_env *env, an_term x, rocksdb_optional_Bytes *out, ng_fail *fail) {
  an_term v;
  memset(out, 0, sizeof *out);
  if (!an_get_optional(env, x, &out->some, &v)) return ng_expected(fail, "Optional[Bytes]");
  return !out->some || rocksdb_native_item_Bytes(env, v, &out->value, fail) || ng_at(fail, "some");
}

bool rocksdb_optional_Bytes_get(an_env *env, an_term t, rocksdb_optional_Bytes *out) {
  ng_fail fail;
  return rocksdb_native_get_optional_Bytes(env, t, out, &fail) || ng_raise(env, "", "Optional[Bytes]", &fail);
}

an_term rocksdb_result_Db_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

an_term rocksdb_result_Void_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

an_term rocksdb_optional_Bytes_some(an_env *env, ng_buf value) {
  return an_some(env, an_bytes(env, value.data, value.len));
}

an_term rocksdb_result_optional_Bytes_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

void rocksdb_list_Entry_begin(an_env *env, rocksdb_list_Entry_builder *b, size_t hint) { an_list_begin(env, &b->builder, hint); }

void rocksdb_list_Entry_push(an_env *env, rocksdb_list_Entry_builder *b, rocksdb_Entry value) {
  an_list_push(env, &b->builder, rocksdb_Entry_make(env, &value));
}

an_term rocksdb_list_Entry_end(an_env *env, rocksdb_list_Entry_builder *b) { return an_list_end(env, &b->builder); }

an_term rocksdb_result_list_Entry_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

static an_term rocksdb_native_open(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_str a0;
  if (!an_get_string(env, argv[0], &a0.data, &a0.len)) return an_badarg(env, 0);
  return rocksdb_open(env, a0);
}

static an_term rocksdb_native_close(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct rocksdb_Db_state *a0 = rocksdb_Db_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return rocksdb_close(env, a0);
}

static an_term rocksdb_native_get(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct rocksdb_Db_state *a0 = rocksdb_Db_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  ng_buf a1;
  if (!an_get_bytes(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  return rocksdb_get(env, a0, a1);
}

static an_term rocksdb_native_write(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  struct rocksdb_Db_state *a0 = rocksdb_Db_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  rocksdb_list_Write a1;
  if (!rocksdb_native_open_list_Write(env, argv[1], &a1, &fail))
    return ng_fail_argument(env, &fail, "List[Write]", 1);
  a1.argument = 2;
  bool a2;
  if (!an_get_bool(env, argv[2], &a2)) return an_badarg(env, 2);
  return rocksdb_write(env, a0, a1, a2);
}

static an_term rocksdb_native_scan(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  struct rocksdb_Db_state *a0 = rocksdb_Db_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  ng_buf a1;
  if (!an_get_bytes(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  rocksdb_optional_Bytes a2;
  if (!rocksdb_native_get_optional_Bytes(env, argv[2], &a2, &fail))
    return ng_fail_argument(env, &fail, "Optional[Bytes]", 2);
  int64_t a3;
  if (!an_get_int(env, argv[3], &a3)) return an_badarg(env, 3);
  return rocksdb_scan(env, a0, a1, a2, a3);
}

static an_term rocksdb_native_checkpoint(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct rocksdb_Db_state *a0 = rocksdb_Db_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  return rocksdb_checkpoint(env, a0, a1);
}

static const an_function rocksdb_native_functions[] = {
  {"open", "(String) -> Result[Db]", rocksdb_native_open, AN_DIRTY},
  {"close", "(Db) -> Result[Void]", rocksdb_native_close, AN_DIRTY},
  {"get", "(Db, Bytes) -> Result[Optional[Bytes]]", rocksdb_native_get, AN_DIRTY},
  {"write", "(Db, List[Write], Bool) -> Result[Void]", rocksdb_native_write, AN_DIRTY},
  {"scan", "(Db, Bytes, Optional[Bytes], Int) -> Result[List[Entry]]", rocksdb_native_scan, AN_DIRTY},
  {"checkpoint", "(Db, String) -> Result[Void]", rocksdb_native_checkpoint, AN_DIRTY},
};

static const an_type rocksdb_native_types[] = {
  {"Write", AN_ENUM, "Put(Bytes, Bytes) | Delete(Bytes)"},
  {"Entry", AN_STRUCT, "key: Bytes, value: Bytes"},
};

/* Ends the module's one .c file: the tables and agentica_native_init. LOAD is NULL or a const char *(*)(void)
   that runs once at the first call, and refuses the module with the message it returns. */
#define ROCKSDB_NATIVE_MODULE(LOAD) \
  static const an_resource_type rocksdb_native_resources[] = { \
    {"Db", sizeof(struct rocksdb_Db_state), ROCKSDB_Db_FREE}, \
  }; \
  AN_MODULE_TABLES("rocksdb", rocksdb_native_functions, 6, rocksdb_native_types, 2, rocksdb_native_resources, 1, LOAD)
#endif
