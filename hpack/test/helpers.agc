import Hpack from "../src/hpack"

def hdr(name: String, value: String, never_indexed: Bool = false) -> Hpack.Header
  Hpack.Header(name: name.bytes, value: value.bytes, never_indexed: never_indexed)
end

def hex(text: String) -> Bytes = OpenSSL.Digest.hexdecode(text).unwrap!
