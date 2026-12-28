---
title: qr
description: QR codes (ISO/IEC 18004) as squares and as SVG, in byte mode, versions 1 to 40; pure Agentica, no dependency.
category: Data formats
keywords: [qr, qr code, svg, barcode, iso18004, otpauth]
---

`qr` turns a text or bytes into a QR code (ISO/IEC 18004): the squares of the smallest code that holds them, and an SVG picture of those squares. It is pure Agentica, with no C and no dependency, and it reads and writes nothing: no file, no network, no clock. It writes codes and does not read them.

## Install

Needs Agentica 0.46.0 or later. Once the first release is tagged, add it in a project with an `agentica.toml`:

```sh
agentica add qr https://github.com/agentica-lang/packages --tag qr-0.1.0 --subdir qr
```

That writes this line of `agentica.toml`, and the entry of `agentica.lock`:

```toml
[dependencies]
qr = { git = "https://github.com/agentica-lang/packages", tag = "qr-0.1.0", subdir = "qr" }
```

The releases and their notes are in the [changelog](https://github.com/agentica-lang/packages/blob/main/qr/CHANGELOG.md).

## Example

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  code = Qr.encode("HELLO WORLD").unwrap!
  puts("version #{code.version}, level #{code.level.name}, #{code.size} squares a side")
  svg = Qr.svg(code).unwrap!
  puts(svg.include?("viewBox=\"0 0 29 29\""))
end
```

```output
version 1, level M, 21 squares a side
true
```

`svg` is a whole `<svg>` element, to put in a page as it is. It has no width or height, so it takes the size that the page gives it (a class of the style sheet, or an element around it). It has no script, no style and no reference to anything outside, so a strict Content-Security-Policy lets it through.

The squares are there too, to draw them some other way, such as in a terminal. A reader needs the light border around them.

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  code = Qr.encode("HELLO WORLD").unwrap!
  for row in code.rows
    puts(row.map { |dark| square(dark) }.join(""))
  end
end

def square(dark: Bool) -> String
  if dark
    "██"
  else
    "  "
  end
end
```

## A code for an authenticator app

An authenticator app reads the `otpauth://` link of a secret from a code. The secret in this one is invented:

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  uri = "otpauth://totp/Example:ana%40example.com?secret=INVENTEDSECRETONLYFORTHISEXAMPLE&issuer=Example"
  code = Qr.encode(uri).unwrap!
  puts("version #{code.version}, #{code.size} squares a side")
end
```

```output
version 6, 41 squares a side
```

With [totp](https://www.agentica-lang.com/packages/totp/), a dependency of its own, the link comes from the secret:

```agentica {mode="fragment"}
uri = try Totp.provisioning_uri(secret, "ana@example.com", "Example")
svg = try Qr.svg(try Qr.encode(uri))
```

The picture holds the secret: whoever sees it can make the codes. Send the page that shows it with `Cache-Control: no-store`, so that the browser does not keep it, show it only while the user enrolls, and do not log the link or the SVG.

## Limits

- One code holds at most this many bytes, at version 40:

  | Level | Can be lost and still read, about | Bytes |
  |---|---|---|
  | L | 7 % | 2953 |
  | M (default) | 15 % | 2331 |
  | Q | 25 % | 1663 |
  | H | 30 % | 1273 |

- Byte mode only: numbers and capital letters are not packed tighter, so a code of them alone can be larger than another writer makes it.
- No ECI mark says that the bytes of a text are UTF-8. Phones usually guess it; some readers guess another charset for a text with accents (`zbarimg` shows a lone `é` as a Chinese character unless it reads in binary mode).
- No Micro QR, no structured append, no colours or logos, no PNG, and no reading of codes.

## Speed

Median times of `encode` measured with Agentica 0.46.0 on a shared 8-core x86_64 machine with other work running (a busier one took up to half as long again); they grow with the size of the code:

| Bytes, level M | Version | Time |
|---|---|---|
| 14 | 1 | 1.5 ms |
| 100 | 6 | 3 ms |
| 200 | 10 | 5.5 ms |
| 2331 | 40 | 70 ms |

`agentica test` gives a test one million VM steps unless `--max-steps` says more; a code of version 10 takes about that, and one of version 40 about 9 million.

## How it follows the standard

The tables of error correction are those of Table 9 of ISO/IEC 18004; the rest is computed from the rules of the standard. The mask is the one of lowest penalty (§7.8.3), and the standard leaves room in two places, read here so:

- A dark-light-dark-dark-dark-light-dark pattern scores when 4 light modules come before or after it, once when both do. Every such pattern counts, also one that overlaps another, and the quiet zone around the symbol is light.
- The masks are scored before the format and version information are written, the order of the encoding steps of the standard.

Another writer may read these otherwise and pick another mask: every mask gives a code that reads the same. [segno](https://github.com/heuer/segno) 1.6.6, which the tests take symbols from, skips an overlapping pattern.

## API

The functions are in `pkg/qr/qr`.

### `Qr.encode(text: String, level: Qr.Level = M) -> Result[Qr.Code]`

The code of the UTF-8 bytes of `text`, of the smallest version that holds them. A text that no version holds at that level is a `qr.too_long` error (`Qr.TOO_LONG`).

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  puts(Qr.encode("ñandú, ñandú").unwrap!.version)
  puts(Qr.encode("ñandú, ñandú", Qr.Level.H).unwrap!.version)
end
```

```output
2
3
```

### `Qr.encode_bytes(data: Bytes, level: Qr.Level = M) -> Result[Qr.Code]`

The same for bytes.

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  data = List.repeat("x", 2954).join("").bytes
  case Qr.encode_bytes(data, Qr.Level.L)
    ok(code) -> puts(code.version)
    error(e) -> puts("#{e.kind}: #{e.message}")
  end
end
```

```output
qr.too_long: qr: 2954 bytes do not fit in a code of level L, which holds at most 2953
```

### `Qr.svg(code: Qr.Code, border: Int = 4) -> Result[String]`

The code as an SVG element: a light field, and the dark squares as one path, one unit a square. `border` is the quiet zone around it in squares; the standard wants 4. A border below 0 or above `Qr.MAX_BORDER` (1000) is an `argument` error.

```agentica
import Qr from "pkg/qr/qr"

def main() -> Void
  code = Qr.encode("HELLO WORLD").unwrap!
  puts(Qr.svg(code, 0).unwrap!.include?("viewBox=\"0 0 21 21\""))
  puts(Qr.svg(code, -1).ok?)
end
```

```output
true
false
```

### `Qr.Code`

`version` (1 to 40), `level`, `size` (the squares on each side, 17 + 4 × version) and `rows`: the rows from the top, each from the left, `true` for a dark square. The quiet border is not part of them.

### `Qr.Level`

`L`, `M`, `Q` and `H`, from the least error correction to the most.
