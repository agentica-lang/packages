# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- **Breaking:** needs Agentica 0.42.0, the release of the 0.42.0-beta.2 this package ran on, and still http-client 0.9.0. No behaviour change.

## [0.5.0] - 2026-12-08

- **Breaking:** needs Agentica 0.42.0-beta.2 and http-client 0.9.0.
- **Breaking:** with `follow_redirects`, a redirect to another origin keeps only the headers that name no one (`Accept`, `Accept-Encoding`, `Accept-Language`, `User-Agent`, `Range`, `If-Match`, `If-None-Match`, `If-Modified-Since`, `If-Unmodified-Since`, `If-Range` and `Last-Event-ID`); before, only `Authorization` and `Cookie` stayed behind, so a header such as `X-Api-Key` went to the other origin.
- **Breaking:** a redirect that would send a body to another origin (a 307 or 308, or a 301 or 302 of a method other than `POST`) fails with `web_fetch_failed`; before, the body was sent.

## [0.4.1] - 2026-12-04

- Fix `Page.refresh_url` being "" for a meta refresh inside `noscript`, where redirect stubs put it next to their script: `fetch` runs no scripts, so that refresh is the one meant for it (on some sites it leads to a page for clients without JavaScript). `template` and the raw-text elements stay ignored.

## [0.4.0] - 2026-12-04

- Fix a compressed body that the server sent unasked being given as scrubbed text: the request sends `accept-encoding: identity` unless its headers name one, a `gzip`, `x-gzip` or `deflate` body is decoded (the limits count decoded bytes), and any other coding, a part (206) of a coded body, or a body that does not decode fails with `web_fetch_failed`.
- `Page.headers` keeps `retry-after` even when it comes after the first `MAX_HEADERS` (10) headers, so a caller can wait as a 429 or 503 asks.
- Add `Page.refresh_url`: the URL of the first `<meta http-equiv="refresh">` of an HTML page, as the page wrote it, or "" when none. `fetch` does not follow it.

## [0.3.0] - 2026-12-02

- Add `Page.final_url`, the URL that answered: the request URL, or the last hop of the redirects followed, in the form of `canonical_url`.

## [0.2.0] - 2026-11-30

- **Breaking:** needs Agentica 0.40.0. `web_fetch.agc` moved to `src/`, because Agentica 0.40 resolves `pkg/web-fetch/NAME` only inside `src/` of a package that has one; the imports do not change.
- Depends on `http-client` 0.7.0.

## [0.1.0] - 2026-11-30

- Add `web-fetch`, moved from agc-agent's `web_fetch` tool: `fetch` (public addresses only, checked at every hop, with limits on time and size), `failure` and `code_of`, `check_url` and `canonical_url`, and `compact_html`, the cleaning of HTML into compact text for a model; `get` for a plain `GET`. The address rule is always on, with `Settings.public_address` as a seam for tests (http-client 0.6.0). Needs Agentica 0.39.1.
