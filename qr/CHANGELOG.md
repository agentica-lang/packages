# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- Add `qr`: QR codes (ISO/IEC 18004) in byte mode, pure Agentica with no dependency. `Qr.encode` and `Qr.encode_bytes` give a `Qr.Code` (`version`, `level`, `size`, `rows`) of the smallest version, 1 to 40, that holds the data at `Qr.Level` L, M (the default), Q or H, or a `qr.too_long` error; `Qr.svg` draws it as SVG with one path and a quiet border of 4. Needs Agentica 0.46.0.
