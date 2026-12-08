# web-fetch

Fetch a page of the public web for a model and clean it to compact text: public addresses only (checked at every hop), limits on time and size, and HTML cleaned of scripts, styles and hidden nodes. It is the `web_fetch` tool of agc-agent, shared as a package.

This version needs Agentica 0.42.0-beta.2 or later and http-client 0.9.0; `web-fetch-0.4.1` is the last tag for Agentica 0.40 and 0.41. Add it in a project with an `agentica.toml`:

```sh
agentica add web-fetch https://github.com/agentica-lang/packages --tag web-fetch-0.5.0 --subdir web-fetch
```

The docs: https://www.agentica-lang.com/packages/web-fetch/
