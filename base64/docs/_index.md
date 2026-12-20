---
title: base64
description: Base64 (RFC 4648) in pure Agentica, standard alphabet with padding, encode and a strict decode, with no outside-profile builtin.
category: Data formats
keywords: [base64, rfc4648, encoding]
---

`base64` is Base64 of RFC 4648 in pure Agentica: the standard alphabet with `=` padding. It needs no builtin outside the common profile, so it runs where `Base64.strict_encode64` is not available, as on the micro profile.

`Base64` is the name of a builtin module, so a program imports this package under another alias, as `Base64Pure` below. The encoded text is the same one `Base64.strict_encode64` writes.

## Install

Needs Agentica 0.46.0 or later. Add it in a project with an `agentica.toml`, with its prefixed tag and its folder as `--subdir`:

```sh
agentica add base64 https://github.com/agentica-lang/packages --tag base64-0.1.0 --subdir base64
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
base64 = { git = "https://github.com/agentica-lang/packages", tag = "base64-0.1.0", subdir = "base64" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/base64/CHANGELOG.md).

## Example

```agentica
import Base64Pure from "pkg/base64/base64"

def main() -> Void
  puts(Base64Pure.encode("foobar".bytes))
  puts(Base64Pure.decode("Zm9vYmFy").unwrap!.size)
end
```

```output
Zm9vYmFy
6
```

## API

The functions are in `pkg/base64/base64`, imported under an alias of your choice (`Base64` itself is reserved by the builtin).

### `encode(data: Bytes) -> String`

The bytes of `data` as Base64 with padding (RFC 4648 section 4), as `Base64.strict_encode64` writes.

### `decode(text: String) -> Result[Bytes]`

The bytes of a Base64 text, exactly as `encode` writes: the length is a multiple of 4, every character is in the alphabet, `=` padding (at most two) is only at the end, and the padding bits are zero. Anything else is an `error` of kind `base64.malformed` (`Base64Pure.MALFORMED`).
