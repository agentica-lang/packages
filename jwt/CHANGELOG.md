# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [0.1.0] - 2026-12-01

- Add `jwt`: JSON Web Tokens signed with HS256 or HS512. `Jwt.hs256` and `Jwt.hs512` make a key (read with `Jwt.algorithm` and `Jwt.kid`), `Jwt.encode` signs claims under it, and `Jwt.decode` checks a token against a list of keys and `Jwt.Rules` (`issuer`, `audience`, `typ`, `leeway_s`, `max_bytes`, `require_exp`). The key decides the algorithm, so `alg: none` and an algorithm swap are refused; the token's `kid` picks the key; the signature is compared in constant time; and each failure has a kind (`jwt.malformed`, `jwt.key`, `jwt.algorithm`, `jwt.signature`, `jwt.expired`, `jwt.not_yet_valid`, `jwt.claim`). Needs Agentica 0.40.0.
