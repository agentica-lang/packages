/* The C side of `extern module "webauthn"` in native.agc, made by native-gen.
   Do not edit it: change the .agc and make it again. */
#ifndef WEBAUTHN_NATIVE_H
#define WEBAUTHN_NATIVE_H

#include "agentica_native.h"

#if AN_API_MAJOR != 1
#error "webauthn_native.h needs version 1 of the native API (agentica_native.h)"
#endif
#if AN_API_MINOR < 1
#error "webauthn_native.h needs version 1.1 or later of the native API (agentica_native.h)"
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
enum { WEBAUTHN_TYPE_RelyingParty = 0, WEBAUTHN_TYPE_RegistrationStart = 1, WEBAUTHN_TYPE_AuthenticationStart = 2, WEBAUTHN_TYPE_AuthenticationOutcome = 3, WEBAUTHN_TYPE_DiscoverableIdentity = 4 };

/* The fields of RelyingParty, in declared order. */
enum { WEBAUTHN_RelyingParty_id = 0, WEBAUTHN_RelyingParty_origin = 1, WEBAUTHN_RelyingParty_name = 2 };

/* The fields of RegistrationStart, in declared order. */
enum { WEBAUTHN_RegistrationStart_options_json = 0, WEBAUTHN_RegistrationStart_state_json = 1 };

/* The fields of AuthenticationStart, in declared order. */
enum { WEBAUTHN_AuthenticationStart_options_json = 0, WEBAUTHN_AuthenticationStart_state_json = 1 };

/* The fields of AuthenticationOutcome, in declared order. */
enum { WEBAUTHN_AuthenticationOutcome_credential_id = 0, WEBAUTHN_AuthenticationOutcome_counter = 1, WEBAUTHN_AuthenticationOutcome_user_verified = 2, WEBAUTHN_AuthenticationOutcome_backup_eligible = 3, WEBAUTHN_AuthenticationOutcome_backup_state = 4, WEBAUTHN_AuthenticationOutcome_needs_update = 5, WEBAUTHN_AuthenticationOutcome_result_json = 6 };

/* The fields of DiscoverableIdentity, in declared order. */
enum { WEBAUTHN_DiscoverableIdentity_claimed_user_id = 0, WEBAUTHN_DiscoverableIdentity_credential_id = 1 };

/* The structs and enums as C values. A String or Bytes in them is borrowed, a term lasts for the call: keep them
   in C locals. _get reads a term into OUT; false when it is not one, and then the call has failed with the path of
   the first bad part. A function whose signature does not reach the type reads none ("Point: expected Point").
   _make and the constructors (one per variant) make a term. */

typedef struct {
  ng_str id;
  ng_str origin;
  ng_str name;
} webauthn_RelyingParty;
bool webauthn_RelyingParty_get(an_env *env, an_term t, webauthn_RelyingParty *out);

typedef struct {
  ng_str options_json;
  ng_str state_json;
} webauthn_RegistrationStart;
an_term webauthn_RegistrationStart_make(an_env *env, const webauthn_RegistrationStart *value);

typedef struct {
  ng_str options_json;
  ng_str state_json;
} webauthn_AuthenticationStart;
an_term webauthn_AuthenticationStart_make(an_env *env, const webauthn_AuthenticationStart *value);

typedef struct {
  ng_str credential_id;
  int64_t counter;
  bool user_verified;
  bool backup_eligible;
  bool backup_state;
  bool needs_update;
  ng_str result_json;
} webauthn_AuthenticationOutcome;
an_term webauthn_AuthenticationOutcome_make(an_env *env, const webauthn_AuthenticationOutcome *value);

typedef struct {
  ng_str claimed_user_id;
  ng_str credential_id;
} webauthn_DiscoverableIdentity;
an_term webauthn_DiscoverableIdentity_make(an_env *env, const webauthn_DiscoverableIdentity *value);

/* The Lists, Maps, Optionals and Results. A List or Map that is read is a cursor: _next gives 1 for an item, 0 at
   the end, and -1 when the item does not decode: the call has then failed with the path of the item in its own
   List or Map (an item of a List or Map read from another has the path from the inner one, `List[Float].1`),
   after `argument N: ` when the cursor came from an argument (`argument` is then N; it is 0 after _open), and
   every later _next gives -1 too, as after a failed _open. A builder makes one: _begin, then _push (_put for a
   Map), then _end. Cursors and builders hold terms: keep them in C locals, for this call only. An Optional or
   Result that is read is a struct, whose value is zero when there is none and whose error is borrowed as a String
   argument is; _get reads one held as a term. One that is made has _some or _ok (an_none and an_error make the
   others). */

an_term webauthn_result_RegistrationStart_ok(an_env *env, webauthn_RegistrationStart value);

an_term webauthn_result_String_ok(an_env *env, ng_str value);

an_term webauthn_result_AuthenticationStart_ok(an_env *env, webauthn_AuthenticationStart value);

an_term webauthn_result_AuthenticationOutcome_ok(an_env *env, webauthn_AuthenticationOutcome value);

an_term webauthn_result_DiscoverableIdentity_ok(an_env *env, webauthn_DiscoverableIdentity value);

/* Begins passkey registration and returns PublicKeyCredentialCreationOptions JSON and ceremony state JSON. */
an_term webauthn_start_registration(an_env *env, webauthn_RelyingParty rp, ng_str user_id, ng_str user_name, ng_str display_name, ng_str exclude_passkeys_json, ng_str resident_key);

/* Verifies the registration response against the ceremony state and returns the stored passkey JSON. */
an_term webauthn_finish_registration(an_env *env, webauthn_RelyingParty rp, ng_str credential_json, ng_str state_json);

/* Begins passkey authentication and returns PublicKeyCredentialRequestOptions JSON and ceremony state JSON. */
an_term webauthn_start_authentication(an_env *env, webauthn_RelyingParty rp, ng_str passkeys_json);

/* Verifies the authentication assertion against the ceremony state. */
an_term webauthn_finish_authentication(an_env *env, webauthn_RelyingParty rp, ng_str credential_json, ng_str state_json);

/* Begins discoverable (usernameless) authentication: options with no allowed credentials and conditional mediation. */
an_term webauthn_start_discoverable_authentication(an_env *env, webauthn_RelyingParty rp);

/* Reads the user handle and the credential ID of a discoverable assertion, without verifying it. */
an_term webauthn_identify_discoverable_authentication(an_env *env, ng_str credential_json);

/* Verifies a discoverable assertion against the ceremony state and one stored passkey, whose stored owner is
   `owner_user_id`. */
an_term webauthn_finish_discoverable_authentication(an_env *env, webauthn_RelyingParty rp, ng_str credential_json, ng_str state_json, ng_str owner_user_id, ng_str passkey_json);

/* Updates a stored passkey JSON string with counter and backup flags from `outcome`. */
an_term webauthn_update_passkey(an_env *env, ng_str passkey_json, ng_str result_json);

/* Extracts the base64url credential ID from a stored passkey JSON string. */
an_term webauthn_credential_id(an_env *env, ng_str passkey_json);

#ifdef __cplusplus
}
#endif

#endif

/* Outside the include guard, so a file that included the header before it defined the switch still gets this
   part; its own guard keeps it to one copy. */
#if defined(WEBAUTHN_NATIVE_IMPLEMENTATION) && !defined(WEBAUTHN_NATIVE_IMPLEMENTATION_DONE)
#define WEBAUTHN_NATIVE_IMPLEMENTATION_DONE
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

static bool webauthn_native_get_RelyingParty(an_env *env, an_term t, webauthn_RelyingParty *out, ng_fail *fail) {
  an_term x;
  if (!an_get_field(env, t, WEBAUTHN_TYPE_RelyingParty, 0, &x)) return ng_expected(fail, "RelyingParty");
  if (!an_get_string(env, x, &out->id.data, &out->id.len)) return ng_leaf(fail, "String", "id");
  if (!an_get_field(env, t, WEBAUTHN_TYPE_RelyingParty, 1, &x)) return ng_expected(fail, "RelyingParty");
  if (!an_get_string(env, x, &out->origin.data, &out->origin.len)) return ng_leaf(fail, "String", "origin");
  if (!an_get_field(env, t, WEBAUTHN_TYPE_RelyingParty, 2, &x)) return ng_expected(fail, "RelyingParty");
  if (!an_get_string(env, x, &out->name.data, &out->name.len)) return ng_leaf(fail, "String", "name");
  return true;
}

bool webauthn_RelyingParty_get(an_env *env, an_term t, webauthn_RelyingParty *out) {
  ng_fail fail;
  return webauthn_native_get_RelyingParty(env, t, out, &fail) || ng_raise(env, "", "RelyingParty", &fail);
}

an_term webauthn_RegistrationStart_make(an_env *env, const webauthn_RegistrationStart *value) {
  an_term fields[2];
  fields[0] = an_string(env, value->options_json.data, value->options_json.len);
  fields[1] = an_string(env, value->state_json.data, value->state_json.len);
  return an_struct(env, WEBAUTHN_TYPE_RegistrationStart, fields);
}

an_term webauthn_AuthenticationStart_make(an_env *env, const webauthn_AuthenticationStart *value) {
  an_term fields[2];
  fields[0] = an_string(env, value->options_json.data, value->options_json.len);
  fields[1] = an_string(env, value->state_json.data, value->state_json.len);
  return an_struct(env, WEBAUTHN_TYPE_AuthenticationStart, fields);
}

an_term webauthn_AuthenticationOutcome_make(an_env *env, const webauthn_AuthenticationOutcome *value) {
  an_term fields[7];
  fields[0] = an_string(env, value->credential_id.data, value->credential_id.len);
  fields[1] = an_int(env, value->counter);
  fields[2] = an_bool(env, value->user_verified);
  fields[3] = an_bool(env, value->backup_eligible);
  fields[4] = an_bool(env, value->backup_state);
  fields[5] = an_bool(env, value->needs_update);
  fields[6] = an_string(env, value->result_json.data, value->result_json.len);
  return an_struct(env, WEBAUTHN_TYPE_AuthenticationOutcome, fields);
}

an_term webauthn_DiscoverableIdentity_make(an_env *env, const webauthn_DiscoverableIdentity *value) {
  an_term fields[2];
  fields[0] = an_string(env, value->claimed_user_id.data, value->claimed_user_id.len);
  fields[1] = an_string(env, value->credential_id.data, value->credential_id.len);
  return an_struct(env, WEBAUTHN_TYPE_DiscoverableIdentity, fields);
}

an_term webauthn_result_RegistrationStart_ok(an_env *env, webauthn_RegistrationStart value) {
  return an_ok(env, webauthn_RegistrationStart_make(env, &value));
}

an_term webauthn_result_String_ok(an_env *env, ng_str value) {
  return an_ok(env, an_string(env, value.data, value.len));
}

an_term webauthn_result_AuthenticationStart_ok(an_env *env, webauthn_AuthenticationStart value) {
  return an_ok(env, webauthn_AuthenticationStart_make(env, &value));
}

an_term webauthn_result_AuthenticationOutcome_ok(an_env *env, webauthn_AuthenticationOutcome value) {
  return an_ok(env, webauthn_AuthenticationOutcome_make(env, &value));
}

an_term webauthn_result_DiscoverableIdentity_ok(an_env *env, webauthn_DiscoverableIdentity value) {
  return an_ok(env, webauthn_DiscoverableIdentity_make(env, &value));
}

static an_term webauthn_native_start_registration(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  ng_str a2;
  if (!an_get_string(env, argv[2], &a2.data, &a2.len)) return an_badarg(env, 2);
  ng_str a3;
  if (!an_get_string(env, argv[3], &a3.data, &a3.len)) return an_badarg(env, 3);
  ng_str a4;
  if (!an_get_string(env, argv[4], &a4.data, &a4.len)) return an_badarg(env, 4);
  ng_str a5;
  if (!an_get_string(env, argv[5], &a5.data, &a5.len)) return an_badarg(env, 5);
  return webauthn_start_registration(env, a0, a1, a2, a3, a4, a5);
}

static an_term webauthn_native_finish_registration(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  ng_str a2;
  if (!an_get_string(env, argv[2], &a2.data, &a2.len)) return an_badarg(env, 2);
  return webauthn_finish_registration(env, a0, a1, a2);
}

static an_term webauthn_native_start_authentication(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  return webauthn_start_authentication(env, a0, a1);
}

static an_term webauthn_native_finish_authentication(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  ng_str a2;
  if (!an_get_string(env, argv[2], &a2.data, &a2.len)) return an_badarg(env, 2);
  return webauthn_finish_authentication(env, a0, a1, a2);
}

static an_term webauthn_native_start_discoverable_authentication(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  return webauthn_start_discoverable_authentication(env, a0);
}

static an_term webauthn_native_identify_discoverable_authentication(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_str a0;
  if (!an_get_string(env, argv[0], &a0.data, &a0.len)) return an_badarg(env, 0);
  return webauthn_identify_discoverable_authentication(env, a0);
}

static an_term webauthn_native_finish_discoverable_authentication(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_fail fail;
  webauthn_RelyingParty a0;
  if (!webauthn_native_get_RelyingParty(env, argv[0], &a0, &fail)) return ng_fail_argument(env, &fail, "RelyingParty", 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  ng_str a2;
  if (!an_get_string(env, argv[2], &a2.data, &a2.len)) return an_badarg(env, 2);
  ng_str a3;
  if (!an_get_string(env, argv[3], &a3.data, &a3.len)) return an_badarg(env, 3);
  ng_str a4;
  if (!an_get_string(env, argv[4], &a4.data, &a4.len)) return an_badarg(env, 4);
  return webauthn_finish_discoverable_authentication(env, a0, a1, a2, a3, a4);
}

static an_term webauthn_native_update_passkey(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_str a0;
  if (!an_get_string(env, argv[0], &a0.data, &a0.len)) return an_badarg(env, 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  return webauthn_update_passkey(env, a0, a1);
}

static an_term webauthn_native_credential_id(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  ng_str a0;
  if (!an_get_string(env, argv[0], &a0.data, &a0.len)) return an_badarg(env, 0);
  return webauthn_credential_id(env, a0);
}

static const an_function webauthn_native_functions[] = {
  {"start_registration", "(RelyingParty, String, String, String, String, String) -> Result[RegistrationStart]", webauthn_native_start_registration, AN_DIRTY},
  {"finish_registration", "(RelyingParty, String, String) -> Result[String]", webauthn_native_finish_registration, AN_DIRTY},
  {"start_authentication", "(RelyingParty, String) -> Result[AuthenticationStart]", webauthn_native_start_authentication, AN_DIRTY},
  {"finish_authentication", "(RelyingParty, String, String) -> Result[AuthenticationOutcome]", webauthn_native_finish_authentication, AN_DIRTY},
  {"start_discoverable_authentication", "(RelyingParty) -> Result[AuthenticationStart]", webauthn_native_start_discoverable_authentication, AN_DIRTY},
  {"identify_discoverable_authentication", "(String) -> Result[DiscoverableIdentity]", webauthn_native_identify_discoverable_authentication, AN_DIRTY},
  {"finish_discoverable_authentication", "(RelyingParty, String, String, String, String) -> Result[AuthenticationOutcome]", webauthn_native_finish_discoverable_authentication, AN_DIRTY},
  {"update_passkey", "(String, String) -> Result[String]", webauthn_native_update_passkey, AN_SHORT},
  {"credential_id", "(String) -> Result[String]", webauthn_native_credential_id, AN_SHORT},
};

static const an_type webauthn_native_types[] = {
  {"RelyingParty", AN_STRUCT, "id: String, origin: String, name: String"},
  {"RegistrationStart", AN_STRUCT, "options_json: String, state_json: String"},
  {"AuthenticationStart", AN_STRUCT, "options_json: String, state_json: String"},
  {"AuthenticationOutcome", AN_STRUCT, "credential_id: String, counter: Int, user_verified: Bool, backup_eligible: Bool, backup_state: Bool, needs_update: Bool, result_json: String"},
  {"DiscoverableIdentity", AN_STRUCT, "claimed_user_id: String, credential_id: String"},
};

/* Ends the module's one .c file: the tables and agentica_native_init. LOAD is NULL or a const char *(*)(void)
   that runs once at the first call, and refuses the module with the message it returns. */
#define WEBAUTHN_NATIVE_MODULE(LOAD) AN_MODULE_TABLES("webauthn", webauthn_native_functions, 9, webauthn_native_types, 5, NULL, 0, LOAD)
#endif
