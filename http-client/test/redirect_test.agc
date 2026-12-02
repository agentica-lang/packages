import HTTP from "std/http"
import Redirect from "../src/redirect"
import {Hop} from "../src/redirect"
import Url from "../src/url"

private

def hop(url: String, headers: List[HTTP.Header]) -> Hop
  Hop(method: "POST", target: Url.resolve("", url).unwrap!, headers: headers, body: "data".bytes)
end

def kind(result: Result[Hop]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> e.kind
  end
end

def names(result: Result[Hop]) -> List[String] = result.unwrap!.headers.map { |header| header.name }

def test_a_redirect_from_https_to_http_or_with_a_space_is_refused() -> Result[Void]
  secure = hop("https://a.example/x", [])
  try Test.eq(
    kind(Redirect.next(secure.target, secure, 302, "http://a.example/y", false)),
    "http_client.redirect.location",
  )

  try Test.eq(kind(Redirect.next(secure.target, secure, 302, "https://b.example/y", false)), "ok")
  Test.eq(kind(Redirect.next(secure.target, secure, 302, "/a b", false)), "http_client.redirect.location")
end

def test_proxy_authorization_goes_to_another_origin_only_through_the_proxy() -> Result[Void]
  first = hop(
    "http://a.example/x",
    [HTTP.Header(name: "Authorization", value: "a"), HTTP.Header(name: "Proxy-Authorization", value: "p")],
  )

  try Test.eq(
    names(Redirect.next(first.target, first, 307, "http://a.example/y", false)),
    ["Authorization", "Proxy-Authorization"],
  )

  try Test.eq(names(Redirect.next(first.target, first, 302, "http://b.example/y", true)), ["Proxy-Authorization"])
  try Test.eq(names(Redirect.next(first.target, first, 302, "https://b.example/y", true)), [])
  secure = hop("https://a.example/x", [HTTP.Header(name: "Proxy-Authorization", value: "p")])
  try Test.eq(names(Redirect.next(secure.target, secure, 302, "https://b.example/y", true)), [])
  Test.eq(names(Redirect.next(first.target, first, 302, "http://b.example/y", false)), [])
end

def test_another_origin_gets_only_the_headers_that_name_no_one() -> Result[Void]
  first = Hop(
    method: "GET",
    target: Url.resolve("", "http://a.example/x").unwrap!,
    headers: [
      HTTP.Header(name: "X-Api-Key", value: "k"),
      HTTP.Header(name: "Accept", value: "text/event-stream"),
      HTTP.Header(name: "accept-encoding", value: "gzip"),
      HTTP.Header(name: "Accept-Language", value: "en"),
      HTTP.Header(name: "User-Agent", value: "agent"),
      HTTP.Header(name: "Range", value: "bytes=100-"),
      HTTP.Header(name: "Last-Event-ID", value: "7"),
      HTTP.Header(name: "Cookie", value: "c"),
    ],
    body: "".bytes,
  )

  try Test.eq(names(Redirect.next(first.target, first, 302, "/y", false)).size, 8)
  try Test.eq(
    names(Redirect.next(first.target, first, 302, "http://a.example:8080/y", false)),
    ["Accept", "accept-encoding", "Accept-Language", "User-Agent", "Range", "Last-Event-ID"],
  )

  Test.eq(kind(Redirect.next(first.target, first, 307, "http://b.example/y", false)), "ok")
end

def test_a_body_never_goes_to_another_origin() -> Result[Void]
  first = hop("http://a.example/x", [])
  try Test.eq(Redirect.next(first.target, first, 307, "/y", false).unwrap!.body, "data".bytes)
  for status in [307, 308]
    try Test.eq(
      kind(Redirect.next(first.target, first, status, "http://b.example/y", false)),
      "http_client.redirect.body",
    )
  end

  put = first.with(method: "PUT")
  for status in [301, 302]
    try Test.eq(kind(Redirect.next(put.target, put, status, "http://b.example/y", false)), "http_client.redirect.body")
  end

  try Test.eq(kind(Redirect.next(first.target, first, 303, "http://b.example/y", false)), "ok")
  Test.eq(kind(Redirect.next(first.target, first, 302, "http://b.example/y", false)), "ok")
end
