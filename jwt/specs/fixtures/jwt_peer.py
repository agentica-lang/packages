"""An independent JWT peer for the specs of the jwt package, on Python's standard library only.

    python3 -I jwt_peer.py sign HEADER_JSON CLAIMS_JSON SECRET
    python3 -I jwt_peer.py verify ALG SECRET TOKEN

SECRET is unpadded base64url. `sign` writes the header and the claims as given (so a test can send any header, a
repeated member included), signs with HMAC-SHA256 for `"alg": "HS256"`, HMAC-SHA512 for `"HS512"`, an empty
signature for `"none"` and HMAC-SHA256 for anything else, and prints the token. `verify` checks a compact token as
RFC 7515 and RFC 7519 say, with the algorithm given by the caller and never by the header, and prints the claims, or
`refused` and exits 1.
"""

import base64
import binascii
import hashlib
import hmac
import json
import re
import sys

HASHES = {"HS256": hashlib.sha256, "HS512": hashlib.sha512}
PART = re.compile(r"[A-Za-z0-9_-]*")


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def unb64(text: str) -> bytes:
    if not PART.fullmatch(text) or len(text) % 4 == 1:
        raise ValueError("not unpadded base64url")
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def sign(header: str, claims: str, secret: str) -> str:
    parsed = json.loads(header)
    alg = parsed.get("alg") if isinstance(parsed, dict) else None
    signing_input = b64(header.encode()) + "." + b64(claims.encode())
    if alg == "none":
        return signing_input + "."
    mac = hmac.new(unb64(secret), signing_input.encode(), HASHES.get(alg, hashlib.sha256)).digest()
    return signing_input + "." + b64(mac)


def verify(alg: str, secret: str, token: str) -> object:
    parts = token.split(".")
    if len(parts) != 3:
        raise ValueError("three parts")
    header = json.loads(unb64(parts[0]))
    if header.get("alg") != alg:
        raise ValueError("alg")
    expected = hmac.new(unb64(secret), (parts[0] + "." + parts[1]).encode(), HASHES[alg]).digest()
    if not hmac.compare_digest(expected, unb64(parts[2])):
        raise ValueError("signature")
    return json.loads(unb64(parts[1]))


def main(args: list[str]) -> int:
    if len(args) == 4 and args[0] == "sign":
        print(sign(args[1], args[2], args[3]))
        return 0
    if len(args) == 4 and args[0] == "verify":
        try:
            claims = verify(args[1], args[2], args[3])
        except (ValueError, KeyError, binascii.Error):
            print("refused")
            return 1
        print(json.dumps(claims, ensure_ascii=False))
        return 0
    sys.exit("usage: jwt_peer.py sign HEADER_JSON CLAIMS_JSON SECRET | verify ALG SECRET TOKEN")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
