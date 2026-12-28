# qr

QR codes (ISO/IEC 18004) for Agentica: a text or bytes to the squares of the smallest code that holds them (versions 1 to 40, levels L, M, Q and H, byte mode), and those squares to an SVG text with no script, style or outside reference, for a page under a strict Content-Security-Policy. It is pure Agentica: no native module, no dependency, no file or network. It writes codes and does not read them.

Needs Agentica 0.46.0 or later. Once the first release is tagged, add it in a project with an `agentica.toml`:

```sh
agentica add qr https://github.com/agentica-lang/packages --tag qr-0.1.0 --subdir qr
```

The docs, with examples, limits and the API: <https://www.agentica-lang.com/packages/qr/>.
