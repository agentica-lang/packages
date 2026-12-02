## Software WebAuthn ES256 authenticator for BDD specs, backed by the `openssl` CLI.

## A generated P-256 credential bound to an origin.
struct Credential
  key_pem_path: String
  cred_id_b64: String
  x_b64: String
  y_b64: String
  origin: String
end

## Generates a fresh ES256 keypair in `work_dir` for `origin`.
def create(work_dir: String, origin: String) -> Result[Credential]
  key_path = "#{work_dir}/key.pem"
  pub_path = "#{work_dir}/pub.der"
  try run_openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key_path])
  try run_openssl(["ec", "-in", key_path, "-pubout", "-outform", "DER", "-out", pub_path])
  pub_der = try read_file_bytes(pub_path)
  return error("unexpected public key DER length: #{pub_der.length}") if pub_der.length != 91

  return error("expected uncompressed EC point") if pub_der[26] != 4

  cred_id = OpenSSL.Random.random_bytes(32)
  ok(
    Credential(
      key_pem_path: key_path,
      cred_id_b64: b64u(cred_id),
      x_b64: b64u(pub_der.slice(27, 32)),
      y_b64: b64u(pub_der.slice(59, 32)),
      origin: origin,
    ),
  )
end

## Produces a RegisterPublicKeyCredential JSON string for `options_json`.
def register(cred: Credential, options_json: String, rp_id_override: Optional[String] = none) -> Result[String]
  root = try JSON.parse(options_json)
  pub = try root.get("publicKey")
  challenge = try (try pub.get("challenge")).string
  rp = try pub.get("rp")
  rp_id = case rp_id_override
    some(id) -> id
    none -> try (try rp.get("id")).string
  end

  client_data = encode_map({
    "type": JSON.from("webauthn.create"),
    "challenge": JSON.from(challenge),
    "origin": JSON.from(cred.origin),
    "crossOrigin": JSON.from(false),
  })

  cred_id = try Base64.urlsafe_decode64(cred.cred_id_b64)
  x = try Base64.urlsafe_decode64(cred.x_b64)
  y = try Base64.urlsafe_decode64(cred.y_b64)
  cose_key = encode_cose_p256(x, y)
  rp_hash = OpenSSL.Digest.sha256(rp_id.bytes)
  flags_and_count = Bytes.from_list([0x45, 0, 0, 0, 0]).unwrap!
  aaguid = Bytes.from_list(List.repeat(0, 16)).unwrap!
  id_len = cred_id.length
  id_len_bytes = Bytes.from_list([id_len / 256, id_len % 256]).unwrap!
  auth_data = Bytes.concat([rp_hash, flags_and_count, aaguid, id_len_bytes, cred_id, cose_key])
  att_obj = encode_attestation_none(auth_data)
  response = JSON.from({
    "clientDataJSON": JSON.from(b64u(client_data.bytes)),
    "attestationObject": JSON.from(b64u(att_obj)),
  })

  ok(
    encode_map({
      "id": JSON.from(cred.cred_id_b64),
      "rawId": JSON.from(cred.cred_id_b64),
      "type": JSON.from("public-key"),
      "response": response,
    }),
  )
end

## Produces a PublicKeyCredential assertion JSON string for `options_json` with `counter`; a discoverable credential
## answers with its `user_handle` (base64url); `user_verified` sets the UV flag.
def authenticate(
  cred: Credential,
  options_json: String,
  counter: Int,
  work_dir: String,
  rp_id_override: Optional[String] = none,
  key_pem_override: Optional[String] = none,
  user_handle: Optional[String] = none,
  user_verified: Bool = true,
) -> Result[String]
  root = try JSON.parse(options_json)
  pub = try root.get("publicKey")
  challenge = try (try pub.get("challenge")).string
  rp_id = case rp_id_override
    some(id) -> id
    none -> try (try pub.get("rpId")).string
  end

  signing_key = case key_pem_override
    some(path) -> path
    none -> cred.key_pem_path
  end

  client_data = encode_map({
    "type": JSON.from("webauthn.get"),
    "challenge": JSON.from(challenge),
    "origin": JSON.from(cred.origin),
    "crossOrigin": JSON.from(false),
  })

  client_data_bytes = client_data.bytes
  client_hash = OpenSSL.Digest.sha256(client_data_bytes)
  rp_hash = OpenSSL.Digest.sha256(rp_id.bytes)
  c3 = counter % 256
  c2 = (counter / 256) % 256
  c1 = (counter / 65536) % 256
  c0 = (counter / 16777216) % 256
  flags = case user_verified
    true -> 0x05
    _ -> 0x01
  end

  flags_and_count = Bytes.from_list([flags, c0, c1, c2, c3]).unwrap!
  auth_data = Bytes.concat([rp_hash, flags_and_count])
  signed_payload = Bytes.concat([auth_data, client_hash])
  msg_path = "#{work_dir}/msg.bin"
  sig_path = "#{work_dir}/sig.bin"
  try write_file_bytes(msg_path, signed_payload)
  try run_openssl(["dgst", "-sha256", "-sign", signing_key, "-out", sig_path, msg_path])
  sig = try read_file_bytes(sig_path)
  fields = {
    "clientDataJSON": JSON.from(b64u(client_data_bytes)),
    "authenticatorData": JSON.from(b64u(auth_data)),
    "signature": JSON.from(b64u(sig)),
  }

  response = case user_handle
    some(handle) -> JSON.from(fields.put("userHandle", JSON.from(handle)))
    none -> JSON.from(fields)
  end

  ok(
    encode_map({
      "id": JSON.from(cred.cred_id_b64),
      "rawId": JSON.from(cred.cred_id_b64),
      "type": JSON.from("public-key"),
      "response": response,
    }),
  )
end

private

def b64u(data: Bytes) -> String = Base64.urlsafe_encode64(data, padding: false)

def encode_map(m: Map[String, JSON.Value]) -> String = JSON.encode(JSON.from(m))

def read_file_bytes(path: String) -> Result[Bytes] = File.open(path) do |f| File.read_bytes(f, 65536) end

def write_file_bytes(path: String, data: Bytes) -> Result[Void]
  File.open(path, "write") do |f| File.write_bytes(f, data) end
end

def run_openssl(args: List[String]) -> Result[Void]
  proc = try Process.spawn_captured("openssl", args)
  out = try Process.output(proc, 10_000)
  code = try Process.wait(proc, 10_000)
  return error("openssl failed (#{code}): #{out.stderr}") if code != 0

  ok()
end

def cbor_bytes(data: Bytes) -> Bytes
  len = data.length
  return Bytes.concat([Bytes.from_list([0x40 + len]).unwrap!, data]) if len < 24

  return Bytes.concat([Bytes.from_list([0x58, len]).unwrap!, data]) if len < 256

  Bytes.concat([Bytes.from_list([0x59, len / 256, len % 256]).unwrap!, data])
end

def cbor_text(text: String) -> Bytes
  raw = text.bytes
  Bytes.concat([Bytes.from_list([0x60 + raw.length]).unwrap!, raw])
end

def encode_cose_p256(x: Bytes, y: Bytes) -> Bytes
  # COSE_Key: {1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}
  Bytes.concat([
    Bytes.from_list([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21]).unwrap!,
    cbor_bytes(x),
    Bytes.from_list([0x22]).unwrap!,
    cbor_bytes(y),
  ])
end

def encode_attestation_none(auth_data: Bytes) -> Bytes
  # {"fmt": "none", "attStmt": {}, "authData": auth_data}
  Bytes.concat([
    Bytes.from_list([0xa3]).unwrap!,
    cbor_text("fmt"),
    cbor_text("none"),
    cbor_text("attStmt"),
    Bytes.from_list([0xa0]).unwrap!,
    cbor_text("authData"),
    cbor_bytes(auth_data),
  ])
end
