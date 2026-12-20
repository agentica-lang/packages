---
title: sha1
description: The SHA-1 digest (RFC 3174) in pure Agentica, with no outside-profile builtin, for profiles where OpenSSL.Digest.sha1 is not available.
category: Data formats
keywords: [sha1, hash, digest, rfc3174]
---

`sha1` is the SHA-1 hash of RFC 3174 in pure Agentica. It needs no builtin outside the common profile, so it runs where `OpenSSL.Digest.sha1` is not available, as on the micro profile. The input may be any size; the padding at 55, 56 and 64 bytes and the 80 rounds are plain arithmetic.

Use it when a protocol asks for SHA-1 and the profile has no digest builtin, as the `Sec-WebSocket-Accept` of RFC 6455 does.

## Install

Needs Agentica 0.46.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add sha1 https://github.com/agentica-lang/packages --tag sha1-0.1.0 --subdir sha1
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
sha1 = { git = "https://github.com/agentica-lang/packages", tag = "sha1-0.1.0", subdir = "sha1" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/sha1/CHANGELOG.md).

## Example

```agentica
import Sha1 from "pkg/sha1/sha1"

def main() -> Void
  digest = Sha1.digest("abc".bytes)
  puts(digest.size)
  puts(digest.at(0))
end
```

```output
20
169
```

## API

The functions are in `pkg/sha1/sha1`.

### `Sha1.digest(data: Bytes) -> Bytes`

The SHA-1 digest of `data` (RFC 3174): 20 bytes. Of `"abc"` it is `a9993e364706816aba3e25717850c26c9cd0d89d` in hex.

The padding works on a list of the input bytes, so the cost is linear in the size with a plain constant, and the tests keep to inputs a step budget holds: the million-`a` vector of RFC 3174 (test 3) takes over 80 million steps — about two seconds as a hosted program — so no step-budgeted test carries it. The protocol inputs this package serves are short (the 60 bytes of a `Sec-WebSocket-Accept`).
