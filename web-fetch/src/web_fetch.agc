## Fetch a page of the public web for a model, and clean it: `fetch` makes the request (public addresses only, checked
## at every hop), `check_url` is the URL check it makes first, and `compact_html` the cleaning of HTML into compact
## text. The code is agc-agent's `web_fetch` tool, shared here.
##
## The text of a page is the page's, whatever it says: give it to a model as untrusted data.

import Fetch from "fetch"
import HtmlCompact from "html_compact"
import Url from "url"

export Fetch.Settings
export Fetch.FetchArgs
export Fetch.Page
export Fetch.Failure
export Fetch.fetch
export Fetch.get
export Fetch.failure
export Fetch.code_of
export Fetch.method_of

## The most headers that a `Page` keeps, besides a `retry-after` that comes after them.
MAX_HEADERS = Fetch.MAX_HEADERS

## The error codes of a `Failure`.
PRIVATE_ADDRESS = Fetch.PRIVATE_ADDRESS
INVALID_URL = Fetch.INVALID_URL
INVALID_REQUEST = Fetch.INVALID_REQUEST
TIMEOUT = Fetch.TIMEOUT
FAILED = Fetch.FAILED

## `url` stripped, when it is an `http` or `https` URL that `fetch` would try; else an error of kind `web_fetch.url` or
## `web_fetch.private_address` (see `src/url.agc`).
def check_url(url: String) -> Result[String] = Url.check(url)

## `url` as a rule matches it: the scheme and the host in lower case, no trailing dot, no default port, `/` for no path.
def canonical_url(url: String) -> Result[String] = Url.canonical(url)

## The compact text of a page of HTML (`src/html_compact.agc`): it never fails, and is empty for a page with no text.
def compact_html(html: String) -> String = HtmlCompact.compact(html)
