# jwt

JSON Web Tokens signed with HS256 or HS512 for Agentica: the key decides the algorithm (`alg: none` and algorithm swaps are refused), the token's `kid` picks the key for rotation, the signature is compared in constant time, and rules check `exp`, `nbf`, `iat`, `iss`, `aud`, `typ` and the size. It is written in Agentica over the `OpenSSL.HMAC`, `Base64` and `JSON` builtins.

Needs Agentica 0.40.0 or later. Add it in a project with an `agentica.toml`:

```sh
agentica add jwt https://github.com/agentica-lang/packages --tag jwt-0.1.0 --subdir jwt
```

The docs, with examples and the API: <https://www.agentica-lang.com/packages/jwt/>.
