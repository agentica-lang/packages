#define WEBAUTHN_NATIVE_IMPLEMENTATION
#include "webauthn_native.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
  uint8_t *ptr;
  size_t len;
} WebauthnBuf;

typedef struct {
  bool ok;
  WebauthnBuf data;
  WebauthnBuf error;
} WebauthnStrResult;

typedef struct {
  bool ok;
  WebauthnBuf options;
  WebauthnBuf state;
  WebauthnBuf error;
} WebauthnStartResult;

typedef struct {
  bool ok;
  WebauthnBuf cred_id;
  int64_t counter;
  bool user_verified;
  bool backup_eligible;
  bool backup_state;
  bool needs_update;
  WebauthnBuf result_json;
  WebauthnBuf error;
} WebauthnAuthResult;

typedef struct {
  bool ok;
  WebauthnBuf user_id;
  WebauthnBuf cred_id;
  WebauthnBuf error;
} WebauthnIdentityResult;

extern void webauthn_rs_free_buf(WebauthnBuf buf);

extern WebauthnStartResult webauthn_rs_start_registration(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len,
  const char *user_id_ptr, size_t user_id_len,
  const char *user_name_ptr, size_t user_name_len,
  const char *display_name_ptr, size_t display_name_len,
  const char *exclude_ptr, size_t exclude_len,
  const char *resident_key_ptr, size_t resident_key_len);

extern WebauthnStrResult webauthn_rs_finish_registration(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len,
  const char *credential_ptr, size_t credential_len,
  const char *state_ptr, size_t state_len);

extern WebauthnStartResult webauthn_rs_start_authentication(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len,
  const char *passkeys_ptr, size_t passkeys_len);

extern WebauthnAuthResult webauthn_rs_finish_authentication(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len,
  const char *credential_ptr, size_t credential_len,
  const char *state_ptr, size_t state_len);

extern WebauthnStartResult webauthn_rs_start_discoverable_authentication(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len);

extern WebauthnIdentityResult webauthn_rs_identify_discoverable_authentication(
  const char *credential_ptr, size_t credential_len);

extern WebauthnAuthResult webauthn_rs_finish_discoverable_authentication(
  const char *rp_id_ptr, size_t rp_id_len,
  const char *rp_origin_ptr, size_t rp_origin_len,
  const char *rp_name_ptr, size_t rp_name_len,
  const char *credential_ptr, size_t credential_len,
  const char *state_ptr, size_t state_len,
  const char *owner_user_id_ptr, size_t owner_user_id_len,
  const char *passkey_ptr, size_t passkey_len);

extern WebauthnStrResult webauthn_rs_update_passkey(
  const char *passkey_ptr, size_t passkey_len,
  const char *result_ptr, size_t result_len);

extern WebauthnStrResult webauthn_rs_credential_id(const char *passkey_ptr, size_t passkey_len);

static ng_str as_str(WebauthnBuf buf) {
  return (ng_str){buf.ptr ? (const char *)buf.ptr : "", buf.len};
}

static an_term fail_buf(an_env *env, WebauthnBuf err) {
  an_term out = an_error(env, err.ptr ? (const char *)err.ptr : "", err.len);
  webauthn_rs_free_buf(err);
  return out;
}

an_term webauthn_start_registration(
  an_env *env,
  webauthn_RelyingParty rp,
  ng_str user_id,
  ng_str user_name,
  ng_str display_name,
  ng_str exclude_passkeys_json,
  ng_str resident_key
) {
  WebauthnStartResult res = webauthn_rs_start_registration(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len,
    user_id.data, user_id.len,
    user_name.data, user_name.len,
    display_name.data, display_name.len,
    exclude_passkeys_json.data, exclude_passkeys_json.len,
    resident_key.data, resident_key.len
  );
  if (!res.ok) {
    webauthn_rs_free_buf(res.options);
    webauthn_rs_free_buf(res.state);
    return fail_buf(env, res.error);
  }
  webauthn_RegistrationStart start = {as_str(res.options), as_str(res.state)};
  an_term out = webauthn_result_RegistrationStart_ok(env, start);
  webauthn_rs_free_buf(res.options);
  webauthn_rs_free_buf(res.state);
  webauthn_rs_free_buf(res.error);
  return out;
}

an_term webauthn_finish_registration(
  an_env *env,
  webauthn_RelyingParty rp,
  ng_str credential_json,
  ng_str state_json
) {
  WebauthnStrResult res = webauthn_rs_finish_registration(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len,
    credential_json.data, credential_json.len,
    state_json.data, state_json.len
  );
  if (!res.ok) {
    webauthn_rs_free_buf(res.data);
    return fail_buf(env, res.error);
  }
  an_term out = webauthn_result_String_ok(env, as_str(res.data));
  webauthn_rs_free_buf(res.data);
  webauthn_rs_free_buf(res.error);
  return out;
}

static an_term authentication_start(an_env *env, WebauthnStartResult res) {
  if (!res.ok) {
    webauthn_rs_free_buf(res.options);
    webauthn_rs_free_buf(res.state);
    return fail_buf(env, res.error);
  }
  webauthn_AuthenticationStart start = {as_str(res.options), as_str(res.state)};
  an_term out = webauthn_result_AuthenticationStart_ok(env, start);
  webauthn_rs_free_buf(res.options);
  webauthn_rs_free_buf(res.state);
  webauthn_rs_free_buf(res.error);
  return out;
}

an_term webauthn_start_authentication(an_env *env, webauthn_RelyingParty rp, ng_str passkeys_json) {
  return authentication_start(env, webauthn_rs_start_authentication(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len,
    passkeys_json.data, passkeys_json.len
  ));
}

an_term webauthn_start_discoverable_authentication(an_env *env, webauthn_RelyingParty rp) {
  return authentication_start(env, webauthn_rs_start_discoverable_authentication(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len
  ));
}

an_term webauthn_identify_discoverable_authentication(an_env *env, ng_str credential_json) {
  WebauthnIdentityResult res = webauthn_rs_identify_discoverable_authentication(
    credential_json.data, credential_json.len
  );
  if (!res.ok) {
    webauthn_rs_free_buf(res.user_id);
    webauthn_rs_free_buf(res.cred_id);
    return fail_buf(env, res.error);
  }
  webauthn_DiscoverableIdentity identity = {as_str(res.user_id), as_str(res.cred_id)};
  an_term out = webauthn_result_DiscoverableIdentity_ok(env, identity);
  webauthn_rs_free_buf(res.user_id);
  webauthn_rs_free_buf(res.cred_id);
  webauthn_rs_free_buf(res.error);
  return out;
}

static an_term authentication_outcome(an_env *env, WebauthnAuthResult res) {
  if (!res.ok) {
    webauthn_rs_free_buf(res.cred_id);
    webauthn_rs_free_buf(res.result_json);
    return fail_buf(env, res.error);
  }
  webauthn_AuthenticationOutcome outcome = {
    as_str(res.cred_id),
    res.counter,
    res.user_verified,
    res.backup_eligible,
    res.backup_state,
    res.needs_update,
    as_str(res.result_json),
  };
  an_term out = webauthn_result_AuthenticationOutcome_ok(env, outcome);
  webauthn_rs_free_buf(res.cred_id);
  webauthn_rs_free_buf(res.result_json);
  webauthn_rs_free_buf(res.error);
  return out;
}

an_term webauthn_finish_authentication(
  an_env *env,
  webauthn_RelyingParty rp,
  ng_str credential_json,
  ng_str state_json
) {
  return authentication_outcome(env, webauthn_rs_finish_authentication(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len,
    credential_json.data, credential_json.len,
    state_json.data, state_json.len
  ));
}

an_term webauthn_finish_discoverable_authentication(
  an_env *env,
  webauthn_RelyingParty rp,
  ng_str credential_json,
  ng_str state_json,
  ng_str owner_user_id,
  ng_str passkey_json
) {
  return authentication_outcome(env, webauthn_rs_finish_discoverable_authentication(
    rp.id.data, rp.id.len,
    rp.origin.data, rp.origin.len,
    rp.name.data, rp.name.len,
    credential_json.data, credential_json.len,
    state_json.data, state_json.len,
    owner_user_id.data, owner_user_id.len,
    passkey_json.data, passkey_json.len
  ));
}

an_term webauthn_update_passkey(an_env *env, ng_str passkey_json, ng_str result_json) {
  WebauthnStrResult res = webauthn_rs_update_passkey(
    passkey_json.data, passkey_json.len,
    result_json.data, result_json.len
  );
  if (!res.ok) {
    webauthn_rs_free_buf(res.data);
    return fail_buf(env, res.error);
  }
  an_term out = webauthn_result_String_ok(env, as_str(res.data));
  webauthn_rs_free_buf(res.data);
  webauthn_rs_free_buf(res.error);
  return out;
}

an_term webauthn_credential_id(an_env *env, ng_str passkey_json) {
  WebauthnStrResult res = webauthn_rs_credential_id(passkey_json.data, passkey_json.len);
  if (!res.ok) {
    webauthn_rs_free_buf(res.data);
    return fail_buf(env, res.error);
  }
  an_term out = webauthn_result_String_ok(env, as_str(res.data));
  webauthn_rs_free_buf(res.data);
  webauthn_rs_free_buf(res.error);
  return out;
}

WEBAUTHN_NATIVE_MODULE(NULL)
