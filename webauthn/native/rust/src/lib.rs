use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use std::slice;
use std::str;
use url::Url;
use uuid::Uuid;
use webauthn_rs::prelude::*;

/// Owned byte buffer returned across FFI; freed with `webauthn_rs_free_buf`.
#[repr(C)]
pub struct WebauthnBuf {
    pub ptr: *mut u8,
    pub len: usize,
}

impl WebauthnBuf {
    fn empty() -> Self {
        Self {
            ptr: ptr::null_mut(),
            len: 0,
        }
    }

    fn from_string(s: String) -> Self {
        if s.is_empty() {
            return Self::empty();
        }
        let boxed = s.into_bytes().into_boxed_slice();
        let len = boxed.len();
        let ptr = Box::into_raw(boxed) as *mut u8;
        Self { ptr, len }
    }
}

/// FFI result for operations returning a single UTF-8 string.
#[repr(C)]
pub struct WebauthnStrResult {
    pub ok: bool,
    pub data: WebauthnBuf,
    pub error: WebauthnBuf,
}

impl WebauthnStrResult {
    fn ok(data: String) -> Self {
        Self {
            ok: true,
            data: WebauthnBuf::from_string(data),
            error: WebauthnBuf::empty(),
        }
    }

    fn err(msg: impl ToString) -> Self {
        Self {
            ok: false,
            data: WebauthnBuf::empty(),
            error: WebauthnBuf::from_string(msg.to_string()),
        }
    }
}

/// FFI result for `start_registration` and `start_authentication`.
#[repr(C)]
pub struct WebauthnStartResult {
    pub ok: bool,
    pub options: WebauthnBuf,
    pub state: WebauthnBuf,
    pub error: WebauthnBuf,
}

impl WebauthnStartResult {
    fn ok(options: String, state: String) -> Self {
        Self {
            ok: true,
            options: WebauthnBuf::from_string(options),
            state: WebauthnBuf::from_string(state),
            error: WebauthnBuf::empty(),
        }
    }

    fn err(msg: impl ToString) -> Self {
        Self {
            ok: false,
            options: WebauthnBuf::empty(),
            state: WebauthnBuf::empty(),
            error: WebauthnBuf::from_string(msg.to_string()),
        }
    }
}

/// FFI result for `finish_authentication`.
#[repr(C)]
pub struct WebauthnAuthResult {
    pub ok: bool,
    pub cred_id: WebauthnBuf,
    pub counter: i64,
    pub user_verified: bool,
    pub backup_eligible: bool,
    pub backup_state: bool,
    pub needs_update: bool,
    pub result_json: WebauthnBuf,
    pub error: WebauthnBuf,
}

impl WebauthnAuthResult {
    fn from_result(result: Result<AuthenticationResult, String>) -> Self {
        let encoded = result.and_then(|auth| {
            let result_json = serde_json::to_string(&auth)
                .map_err(|e| format!("failed to encode authentication result: {e}"))?;
            Ok((auth, result_json))
        });
        match encoded {
            Ok((auth, result_json)) => Self {
                ok: true,
                cred_id: WebauthnBuf::from_string(encode_cred_id(auth.cred_id())),
                counter: i64::from(auth.counter()),
                user_verified: auth.user_verified(),
                backup_eligible: auth.backup_eligible(),
                backup_state: auth.backup_state(),
                needs_update: auth.needs_update(),
                result_json: WebauthnBuf::from_string(result_json),
                error: WebauthnBuf::empty(),
            },
            Err(e) => Self::err(e),
        }
    }

    fn err(msg: impl ToString) -> Self {
        Self {
            ok: false,
            cred_id: WebauthnBuf::empty(),
            counter: 0,
            user_verified: false,
            backup_eligible: false,
            backup_state: false,
            needs_update: false,
            result_json: WebauthnBuf::empty(),
            error: WebauthnBuf::from_string(msg.to_string()),
        }
    }
}

/// FFI result for `identify_discoverable_authentication`.
#[repr(C)]
pub struct WebauthnIdentityResult {
    pub ok: bool,
    pub user_id: WebauthnBuf,
    pub cred_id: WebauthnBuf,
    pub error: WebauthnBuf,
}

impl WebauthnIdentityResult {
    fn err(msg: impl ToString) -> Self {
        Self {
            ok: false,
            user_id: WebauthnBuf::empty(),
            cred_id: WebauthnBuf::empty(),
            error: WebauthnBuf::from_string(msg.to_string()),
        }
    }
}

/// Free a buffer previously allocated by this library.
///
/// # Safety
/// `buf` must have been produced by this library and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_free_buf(buf: WebauthnBuf) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !buf.ptr.is_null() && buf.len > 0 {
            drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
                buf.ptr, buf.len,
            )));
        }
    }));
}

/// Read a UTF-8 string from a raw pointer and byte length.
///
/// # Safety
/// If `len > 0`, `ptr` must point to `len` readable bytes for the duration of the call.
unsafe fn read_str<'a>(ptr: *const u8, len: usize, label: &str) -> Result<&'a str, String> {
    if len == 0 {
        return Ok("");
    }
    if ptr.is_null() {
        return Err(format!("{label} pointer is null"));
    }
    let bytes = slice::from_raw_parts(ptr, len);
    str::from_utf8(bytes).map_err(|e| format!("invalid UTF-8 in {label}: {e}"))
}

fn build_webauthn(rp_id: &str, rp_origin: &str, rp_name: &str) -> Result<Webauthn, String> {
    let origin = Url::parse(rp_origin).map_err(|e| format!("invalid origin URL: {e}"))?;
    let mut builder =
        WebauthnBuilder::new(rp_id, &origin).map_err(|e| format!("invalid relying party: {e}"))?;
    if !rp_name.is_empty() {
        builder = builder.rp_name(rp_name);
    }
    builder
        .build()
        .map_err(|e| format!("invalid relying party: {e}"))
}

fn encode_cred_id(cred_id: &CredentialID) -> String {
    encode_b64url(cred_id.as_ref())
}

fn encode_b64url(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(bytes.len().saturating_mul(4).div_ceil(3));
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 0x3f) as usize] as char);
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 0x3f) as usize] as char);
        }
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn start_registration_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
    user_id: &str,
    user_name: &str,
    display_name: &str,
    exclude_passkeys_json: &str,
    resident_key: &str,
) -> Result<(String, String), String> {
    if !matches!(resident_key, "discouraged" | "preferred" | "required") {
        return Err(format!("invalid resident_key: {resident_key}"));
    }
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let uuid = Uuid::parse_str(user_id).map_err(|e| format!("invalid user_id UUID: {e}"))?;

    let exclude_raw: Vec<String> = if exclude_passkeys_json.is_empty() {
        Vec::new()
    } else {
        serde_json::from_str(exclude_passkeys_json)
            .map_err(|e| format!("invalid exclude_passkeys JSON: {e}"))?
    };

    let mut exclude_ids = Vec::with_capacity(exclude_raw.len());
    for raw in exclude_raw {
        let passkey: Passkey =
            serde_json::from_str(&raw).map_err(|e| format!("invalid passkey JSON: {e}"))?;
        exclude_ids.push(passkey.cred_id().clone());
    }
    let exclude = if exclude_ids.is_empty() {
        None
    } else {
        Some(exclude_ids)
    };

    let (ccr, reg_state) = webauthn
        .start_passkey_registration(uuid, user_name, display_name, exclude)
        .map_err(|e| format!("start_registration failed: {e}"))?;

    // Only the options change: the state does not keep the requirement, since a relying party
    // cannot verify where the authenticator stored the key.
    let mut options =
        serde_json::to_value(&ccr).map_err(|e| format!("failed to encode options: {e}"))?;
    let selection = options
        .pointer_mut("/publicKey/authenticatorSelection")
        .and_then(|v| v.as_object_mut())
        .ok_or_else(|| "options have no authenticatorSelection".to_string())?;
    selection.insert("residentKey".into(), resident_key.into());
    selection.insert(
        "requireResidentKey".into(),
        (resident_key == "required").into(),
    );

    let options_json =
        serde_json::to_string(&options).map_err(|e| format!("failed to encode options: {e}"))?;
    let state_json =
        serde_json::to_string(&reg_state).map_err(|e| format!("failed to encode state: {e}"))?;
    Ok((options_json, state_json))
}

fn finish_registration_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
    credential_json: &str,
    state_json: &str,
) -> Result<String, String> {
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let reg: RegisterPublicKeyCredential = serde_json::from_str(credential_json)
        .map_err(|e| format!("invalid credential JSON: {e}"))?;
    let state: PasskeyRegistration =
        serde_json::from_str(state_json).map_err(|e| format!("invalid state JSON: {e}"))?;

    let passkey = webauthn
        .finish_passkey_registration(&reg, &state)
        .map_err(|e| format!("finish_registration failed: {e}"))?;

    serde_json::to_string(&passkey).map_err(|e| format!("failed to encode passkey: {e}"))
}

fn start_authentication_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
    passkeys_json: &str,
) -> Result<(String, String), String> {
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let raw_list: Vec<String> =
        serde_json::from_str(passkeys_json).map_err(|e| format!("invalid passkeys JSON: {e}"))?;
    if raw_list.is_empty() {
        return Err("at least one passkey is required".to_string());
    }

    let mut passkeys = Vec::with_capacity(raw_list.len());
    for raw in raw_list {
        let passkey: Passkey =
            serde_json::from_str(&raw).map_err(|e| format!("invalid passkey JSON: {e}"))?;
        passkeys.push(passkey);
    }

    let (rcr, auth_state) = webauthn
        .start_passkey_authentication(&passkeys)
        .map_err(|e| format!("start_authentication failed: {e}"))?;

    let options_json =
        serde_json::to_string(&rcr).map_err(|e| format!("failed to encode options: {e}"))?;
    let state_json =
        serde_json::to_string(&auth_state).map_err(|e| format!("failed to encode state: {e}"))?;
    Ok((options_json, state_json))
}

fn finish_authentication_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
    credential_json: &str,
    state_json: &str,
) -> Result<AuthenticationResult, String> {
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let cred: PublicKeyCredential = serde_json::from_str(credential_json)
        .map_err(|e| format!("invalid credential JSON: {e}"))?;
    let state: PasskeyAuthentication =
        serde_json::from_str(state_json).map_err(|e| format!("invalid state JSON: {e}"))?;

    webauthn
        .finish_passkey_authentication(&cred, &state)
        .map_err(|e| format!("finish_authentication failed: {e}"))
}

/// The state of a discoverable ceremony, under a key of its own: `PasskeyAuthentication` and
/// `DiscoverableAuthentication` serialize alike, so a state of one ceremony must not finish the other.
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct DiscoverableState {
    discoverable: DiscoverableAuthentication,
}

fn start_discoverable_authentication_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
) -> Result<(String, String), String> {
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let (rcr, auth_state) = webauthn
        .start_discoverable_authentication()
        .map_err(|e| format!("start_discoverable_authentication failed: {e}"))?;
    let options_json =
        serde_json::to_string(&rcr).map_err(|e| format!("failed to encode options: {e}"))?;
    let state_json = serde_json::to_string(&DiscoverableState {
        discoverable: auth_state,
    })
    .map_err(|e| format!("failed to encode state: {e}"))?;
    Ok((options_json, state_json))
}

fn user_handle(cred: &PublicKeyCredential) -> Result<Uuid, String> {
    let handle = cred
        .get_user_unique_id()
        .ok_or_else(|| "assertion has no userHandle".to_string())?;
    Uuid::from_slice(handle).map_err(|_| "userHandle is not a UUID".to_string())
}

fn identify_discoverable_authentication_inner(
    credential_json: &str,
) -> Result<(String, String), String> {
    let cred: PublicKeyCredential = serde_json::from_str(credential_json)
        .map_err(|e| format!("invalid credential JSON: {e}"))?;
    let user_id = user_handle(&cred)?;
    let cred_id = encode_b64url(cred.get_credential_id());
    Ok((user_id.to_string(), cred_id))
}

fn finish_discoverable_authentication_inner(
    rp_id: &str,
    rp_origin: &str,
    rp_name: &str,
    credential_json: &str,
    state_json: &str,
    owner_user_id: &str,
    passkey_json: &str,
) -> Result<AuthenticationResult, String> {
    let webauthn = build_webauthn(rp_id, rp_origin, rp_name)?;
    let cred: PublicKeyCredential = serde_json::from_str(credential_json)
        .map_err(|e| format!("invalid credential JSON: {e}"))?;
    let state: DiscoverableState =
        serde_json::from_str(state_json).map_err(|e| format!("invalid state JSON: {e}"))?;
    let passkey: Passkey =
        serde_json::from_str(passkey_json).map_err(|e| format!("invalid passkey JSON: {e}"))?;
    let expected =
        Uuid::parse_str(owner_user_id).map_err(|e| format!("invalid owner_user_id UUID: {e}"))?;
    let result = webauthn
        .finish_discoverable_authentication_v2(&cred, state.discoverable, &passkey)
        .map_err(|e| format!("finish_discoverable_authentication failed: {e}"))?;
    // The signature does not cover userHandle, so the owner the caller stored must be the one the
    // authenticator names (WebAuthn §7.2 step 6). Checked after the signature, so an unsigned
    // assertion learns nothing about who owns a credential.
    match user_handle(&cred) {
        Ok(claimed) if claimed == expected => {}
        Ok(_) => return Err(finish_failed("userHandle does not match owner_user_id")),
        Err(e) => return Err(finish_failed(&e)),
    }
    Ok(result)
}

fn finish_failed(reason: &str) -> String {
    format!("finish_discoverable_authentication failed: {reason}")
}

fn update_passkey_inner(passkey_json: &str, result_json: &str) -> Result<String, String> {
    let mut passkey: Passkey =
        serde_json::from_str(passkey_json).map_err(|e| format!("invalid passkey JSON: {e}"))?;
    let auth_result: AuthenticationResult = serde_json::from_str(result_json)
        .map_err(|e| format!("invalid authentication result JSON: {e}"))?;
    if passkey.update_credential(&auth_result).is_none() {
        return Err("credential_id does not match passkey".to_string());
    }
    serde_json::to_string(&passkey).map_err(|e| format!("failed to encode passkey: {e}"))
}

fn credential_id_inner(passkey_json: &str) -> Result<String, String> {
    let passkey: Passkey =
        serde_json::from_str(passkey_json).map_err(|e| format!("invalid passkey JSON: {e}"))?;
    Ok(encode_cred_id(passkey.cred_id()))
}

/// Start a passkey registration ceremony.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_start_registration(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
    user_id_ptr: *const u8,
    user_id_len: usize,
    user_name_ptr: *const u8,
    user_name_len: usize,
    display_name_ptr: *const u8,
    display_name_len: usize,
    exclude_ptr: *const u8,
    exclude_len: usize,
    resident_key_ptr: *const u8,
    resident_key_len: usize,
) -> WebauthnStartResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            let user_id = read_str(user_id_ptr, user_id_len, "user_id")?;
            let user_name = read_str(user_name_ptr, user_name_len, "user_name")?;
            let display_name = read_str(display_name_ptr, display_name_len, "display_name")?;
            let exclude = read_str(exclude_ptr, exclude_len, "exclude_passkeys")?;
            let resident_key = read_str(resident_key_ptr, resident_key_len, "resident_key")?;
            start_registration_inner(
                rp_id,
                rp_origin,
                rp_name,
                user_id,
                user_name,
                display_name,
                exclude,
                resident_key,
            )
        })();
        match result {
            Ok((options, state)) => WebauthnStartResult::ok(options, state),
            Err(e) => WebauthnStartResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStartResult::err("internal panic"),
    }
}

/// Finish a passkey registration ceremony.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_finish_registration(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
    credential_ptr: *const u8,
    credential_len: usize,
    state_ptr: *const u8,
    state_len: usize,
) -> WebauthnStrResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            let credential = read_str(credential_ptr, credential_len, "credential_json")?;
            let state = read_str(state_ptr, state_len, "state_json")?;
            finish_registration_inner(rp_id, rp_origin, rp_name, credential, state)
        })();
        match result {
            Ok(passkey_json) => WebauthnStrResult::ok(passkey_json),
            Err(e) => WebauthnStrResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStrResult::err("internal panic"),
    }
}

/// Start a passkey authentication ceremony.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_start_authentication(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
    passkeys_ptr: *const u8,
    passkeys_len: usize,
) -> WebauthnStartResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            let passkeys = read_str(passkeys_ptr, passkeys_len, "passkeys")?;
            start_authentication_inner(rp_id, rp_origin, rp_name, passkeys)
        })();
        match result {
            Ok((options, state)) => WebauthnStartResult::ok(options, state),
            Err(e) => WebauthnStartResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStartResult::err("internal panic"),
    }
}

/// Finish a passkey authentication ceremony.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_finish_authentication(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
    credential_ptr: *const u8,
    credential_len: usize,
    state_ptr: *const u8,
    state_len: usize,
) -> WebauthnAuthResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            let credential = read_str(credential_ptr, credential_len, "credential_json")?;
            let state = read_str(state_ptr, state_len, "state_json")?;
            finish_authentication_inner(rp_id, rp_origin, rp_name, credential, state)
        })();
        WebauthnAuthResult::from_result(result)
    })) {
        Ok(res) => res,
        Err(_) => WebauthnAuthResult::err("internal panic"),
    }
}

/// Start a discoverable (usernameless) passkey authentication ceremony.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_start_discoverable_authentication(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
) -> WebauthnStartResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            start_discoverable_authentication_inner(rp_id, rp_origin, rp_name)
        })();
        match result {
            Ok((options, state)) => WebauthnStartResult::ok(options, state),
            Err(e) => WebauthnStartResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStartResult::err("internal panic"),
    }
}

/// Read the claimed user and the credential ID of a discoverable assertion, before verifying it.
///
/// # Safety
/// `credential_ptr` and `credential_len` must reference a valid UTF-8 byte slice for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_identify_discoverable_authentication(
    credential_ptr: *const u8,
    credential_len: usize,
) -> WebauthnIdentityResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let credential = read_str(credential_ptr, credential_len, "credential_json")?;
            identify_discoverable_authentication_inner(credential)
        })();
        match result {
            Ok((user_id, cred_id)) => WebauthnIdentityResult {
                ok: true,
                user_id: WebauthnBuf::from_string(user_id),
                cred_id: WebauthnBuf::from_string(cred_id),
                error: WebauthnBuf::empty(),
            },
            Err(e) => WebauthnIdentityResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnIdentityResult::err("internal panic"),
    }
}

/// Finish a discoverable passkey authentication ceremony against one stored passkey.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_finish_discoverable_authentication(
    rp_id_ptr: *const u8,
    rp_id_len: usize,
    rp_origin_ptr: *const u8,
    rp_origin_len: usize,
    rp_name_ptr: *const u8,
    rp_name_len: usize,
    credential_ptr: *const u8,
    credential_len: usize,
    state_ptr: *const u8,
    state_len: usize,
    owner_user_id_ptr: *const u8,
    owner_user_id_len: usize,
    passkey_ptr: *const u8,
    passkey_len: usize,
) -> WebauthnAuthResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let rp_id = read_str(rp_id_ptr, rp_id_len, "rp.id")?;
            let rp_origin = read_str(rp_origin_ptr, rp_origin_len, "rp.origin")?;
            let rp_name = read_str(rp_name_ptr, rp_name_len, "rp.name")?;
            let credential = read_str(credential_ptr, credential_len, "credential_json")?;
            let state = read_str(state_ptr, state_len, "state_json")?;
            let owner_user_id = read_str(owner_user_id_ptr, owner_user_id_len, "owner_user_id")?;
            let passkey = read_str(passkey_ptr, passkey_len, "passkey_json")?;
            finish_discoverable_authentication_inner(
                rp_id,
                rp_origin,
                rp_name,
                credential,
                state,
                owner_user_id,
                passkey,
            )
        })();
        WebauthnAuthResult::from_result(result)
    })) {
        Ok(res) => res,
        Err(_) => WebauthnAuthResult::err("internal panic"),
    }
}

/// Update a serialized passkey JSON string using an authentication result JSON string.
///
/// # Safety
/// All pointer/length pairs must reference valid UTF-8 byte slices for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_update_passkey(
    passkey_ptr: *const u8,
    passkey_len: usize,
    result_ptr: *const u8,
    result_len: usize,
) -> WebauthnStrResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let passkey_json = read_str(passkey_ptr, passkey_len, "passkey_json")?;
            let result_json = read_str(result_ptr, result_len, "result_json")?;
            update_passkey_inner(passkey_json, result_json)
        })();
        match result {
            Ok(updated) => WebauthnStrResult::ok(updated),
            Err(e) => WebauthnStrResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStrResult::err("internal panic"),
    }
}

/// Extract the base64url credential ID from a serialized passkey JSON string.
///
/// # Safety
/// `passkey_ptr` and `passkey_len` must reference a valid UTF-8 byte slice for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn webauthn_rs_credential_id(
    passkey_ptr: *const u8,
    passkey_len: usize,
) -> WebauthnStrResult {
    match catch_unwind(AssertUnwindSafe(|| {
        let result: Result<_, String> = (|| {
            let passkey_json = read_str(passkey_ptr, passkey_len, "passkey_json")?;
            credential_id_inner(passkey_json)
        })();
        match result {
            Ok(id) => WebauthnStrResult::ok(id),
            Err(e) => WebauthnStrResult::err(e),
        }
    })) {
        Ok(res) => res,
        Err(_) => WebauthnStrResult::err("internal panic"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use webauthn_authenticator_rs::softpasskey::SoftPasskey;
    use webauthn_authenticator_rs::WebauthnAuthenticator;

    #[test]
    fn registration_and_authentication_round_trip() {
        let mut auth = SoftPasskey::new(true);
        let rp_id = "example.com";
        let rp_origin = "https://example.com";
        let origin_url = Url::parse(rp_origin).unwrap();
        let user_id = Uuid::new_v4().to_string();

        let (reg_opts_json, reg_state_json) = start_registration_inner(
            rp_id,
            rp_origin,
            "Example",
            &user_id,
            "alice",
            "Alice",
            "[]",
            "discouraged",
        )
        .expect("start_registration");
        let ccr: CreationChallengeResponse = serde_json::from_str(&reg_opts_json).unwrap();
        let reg_cred = auth.do_registration(origin_url.clone(), ccr).unwrap();
        let reg_cred_json = serde_json::to_string(&reg_cred).unwrap();

        let passkey_json =
            finish_registration_inner(rp_id, rp_origin, "Example", &reg_cred_json, &reg_state_json)
                .expect("finish_registration");
        let cred_id = credential_id_inner(&passkey_json).expect("credential_id");
        assert!(!cred_id.is_empty());

        let passkeys_json = serde_json::to_string(&vec![passkey_json]).unwrap();
        let (auth_opts_json, auth_state_json) =
            start_authentication_inner(rp_id, rp_origin, "Example", &passkeys_json)
                .expect("start_authentication");
        let rcr: RequestChallengeResponse = serde_json::from_str(&auth_opts_json).unwrap();
        let auth_cred = auth.do_authentication(origin_url, rcr).unwrap();
        let auth_cred_json = serde_json::to_string(&auth_cred).unwrap();

        let outcome = finish_authentication_inner(
            rp_id,
            rp_origin,
            "Example",
            &auth_cred_json,
            &auth_state_json,
        )
        .expect("finish_authentication");
        assert_eq!(encode_cred_id(outcome.cred_id()), cred_id);
        assert!(outcome.user_verified());
    }

    #[test]
    fn refuses_wrong_origin_and_wrong_rp_id() {
        let mut auth = SoftPasskey::new(true);
        let user_id = Uuid::new_v4().to_string();

        let (reg_opts_json, reg_state_json) = start_registration_inner(
            "example.com",
            "https://example.com",
            "Example",
            &user_id,
            "alice",
            "Alice",
            "[]",
            "discouraged",
        )
        .unwrap();
        let ccr: CreationChallengeResponse = serde_json::from_str(&reg_opts_json).unwrap();
        let wrong_origin = Url::parse("https://evil.example.com").unwrap();
        // Use sub.example.com? SoftPasskey checks rp_id suffix; to test server-side origin rejection,
        // sign for https://sub.example.com (matches rp_id "example.com") while server expects https://example.com.
        let other_origin = Url::parse("https://sub.example.com").unwrap();
        let _ = wrong_origin;
        let reg_cred = auth.do_registration(other_origin, ccr).unwrap();
        let reg_cred_json = serde_json::to_string(&reg_cred).unwrap();

        let err = finish_registration_inner(
            "example.com",
            "https://example.com",
            "Example",
            &reg_cred_json,
            &reg_state_json,
        )
        .unwrap_err();
        assert!(err.contains("finish_registration failed"), "{err}");

        let err_rp = start_registration_inner(
            "other.com",
            "https://example.com",
            "Example",
            &user_id,
            "alice",
            "Alice",
            "[]",
            "discouraged",
        )
        .unwrap_err();
        assert!(err_rp.contains("invalid relying party"), "{err_rp}");
    }

    #[test]
    fn refuses_bad_signature_and_mismatched_state() {
        let mut auth = SoftPasskey::new(true);
        let rp_id = "example.com";
        let rp_origin = "https://example.com";
        let origin_url = Url::parse(rp_origin).unwrap();
        let user_id = Uuid::new_v4().to_string();

        let (reg_opts_json, reg_state_json) = start_registration_inner(
            rp_id,
            rp_origin,
            "Example",
            &user_id,
            "alice",
            "Alice",
            "[]",
            "discouraged",
        )
        .unwrap();
        let ccr: CreationChallengeResponse = serde_json::from_str(&reg_opts_json).unwrap();
        let reg_cred = auth.do_registration(origin_url.clone(), ccr).unwrap();
        let passkey_json = finish_registration_inner(
            rp_id,
            rp_origin,
            "Example",
            &serde_json::to_string(&reg_cred).unwrap(),
            &reg_state_json,
        )
        .unwrap();

        let passkeys_json = serde_json::to_string(&vec![passkey_json]).unwrap();
        let (auth_opts_1, state_1) =
            start_authentication_inner(rp_id, rp_origin, "Example", &passkeys_json).unwrap();
        let (_auth_opts_2, state_2) =
            start_authentication_inner(rp_id, rp_origin, "Example", &passkeys_json).unwrap();

        let rcr_1: RequestChallengeResponse = serde_json::from_str(&auth_opts_1).unwrap();
        let mut auth_cred = auth.do_authentication(origin_url, rcr_1).unwrap();

        // Mismatched / reused state (different challenge)
        let err_state = finish_authentication_inner(
            rp_id,
            rp_origin,
            "Example",
            &serde_json::to_string(&auth_cred).unwrap(),
            &state_2,
        )
        .unwrap_err();
        assert!(
            err_state.contains("finish_authentication failed"),
            "{err_state}"
        );

        // Tampered signature (flip a byte inside the r/s payload, preserving DER header)
        let mut val = serde_json::to_value(&auth_cred).unwrap();
        let sig = val["response"]["signature"].as_str().unwrap().to_string();
        let mut flipped = sig.into_bytes();
        let idx = flipped.len() / 2;
        flipped[idx] = if flipped[idx] == b'A' { b'B' } else { b'A' };
        val["response"]["signature"] =
            serde_json::Value::String(String::from_utf8(flipped).unwrap());
        auth_cred = serde_json::from_value(val).unwrap();

        let err_sig = finish_authentication_inner(
            rp_id,
            rp_origin,
            "Example",
            &serde_json::to_string(&auth_cred).unwrap(),
            &state_1,
        )
        .unwrap_err();
        assert!(
            err_sig.contains("finish_authentication failed"),
            "{err_sig}"
        );
    }

    #[test]
    fn update_passkey_applies_authentication_result() {
        let mut auth = SoftPasskey::new(true);
        let rp_id = "example.com";
        let rp_origin = "https://example.com";
        let origin_url = Url::parse(rp_origin).unwrap();
        let user_id = Uuid::new_v4().to_string();

        let (reg_opts_json, reg_state_json) = start_registration_inner(
            rp_id,
            rp_origin,
            "Example",
            &user_id,
            "alice",
            "Alice",
            "[]",
            "discouraged",
        )
        .unwrap();
        let ccr: CreationChallengeResponse = serde_json::from_str(&reg_opts_json).unwrap();
        let reg_cred = auth.do_registration(origin_url.clone(), ccr).unwrap();
        let passkey_json = finish_registration_inner(
            rp_id,
            rp_origin,
            "Example",
            &serde_json::to_string(&reg_cred).unwrap(),
            &reg_state_json,
        )
        .unwrap();

        let passkeys_json = serde_json::to_string(&vec![passkey_json.clone()]).unwrap();
        let (auth_opts_json, auth_state_json) =
            start_authentication_inner(rp_id, rp_origin, "Example", &passkeys_json).unwrap();
        let rcr: RequestChallengeResponse = serde_json::from_str(&auth_opts_json).unwrap();
        let auth_cred = auth.do_authentication(origin_url, rcr).unwrap();
        let outcome = finish_authentication_inner(
            rp_id,
            rp_origin,
            "Example",
            &serde_json::to_string(&auth_cred).unwrap(),
            &auth_state_json,
        )
        .unwrap();
        let result_json = serde_json::to_string(&outcome).unwrap();
        let updated = update_passkey_inner(&passkey_json, &result_json).unwrap();
        assert!(!updated.is_empty());
    }
}
