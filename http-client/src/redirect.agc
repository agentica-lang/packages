## Where a redirect leads: the next hop of a request after a 301, 302, 303, 307 or 308 with a `Location`.
##
## A 303 turns the method into GET (HEAD stays HEAD), and so do a 301 and a 302 for a POST, as browsers and Req do; a
## 307 and a 308 keep the method and the body. A hop that turns into GET has no body and no `Content-Type`. A hop to
## another origin than the first request's keeps only the headers that name no one (`ANONYMOUS`), and
## `Proxy-Authorization` when a proxy carries every hop and the hop is `http` (an `https` request goes inside the
## tunnel, where the target reads it): the caller set the others for the first origin, and an API key may have any name.
## A hop that keeps its body (a 307 or 308, or a 301 or 302 of another method than POST) to another origin is refused,
## and so is a redirect from https to http.

import Exchange from "exchange"
import HTTP from "std/http"
import Url from "url"

## One hop of a request: the method, where it goes, its headers and its body.
struct Hop
  method: String
  target: Url.Target
  headers: List[HTTP.Header]
  body: Bytes
end

## The `Location` of a redirect, or none for a response that is not one.
def location(response: Exchange.Response) -> Optional[String]
  values = HTTP.header_values(response.headers, "location")
  return none if values.empty? or not REDIRECTS.include?(response.status)

  some(values[0])
end

## The hop after `hop` was answered with `status` and `location`. `first` is the target of the first hop, and
## `proxied` says that a proxy carries every hop. A `Location` that does not read as an http or https URL, that has a
## space or a control character, or that goes from https to http is an `http_client.redirect.location` error; a body
## for another origin is an `http_client.redirect.body` error.
def next(first: Url.Target, hop: Hop, status: Int, location: String, proxied: Bool) -> Result[Hop]
  target = Url.follow(hop.target, location)
  if not target.ok? or not plain?(target.unwrap!.target)
    return Exchange.failure("the redirect to #{location} cannot be followed", "redirect.location")
  end

  if hop.target.scheme == "https" and target.unwrap!.scheme == "http"
    return Exchange.failure("the redirect to #{location} leaves https", "redirect.location")
  end

  method = next_method(hop.method, status)
  headers = hop.headers
  body = hop.body
  if method != hop.method
    headers = without(headers, ["content-type"])
    body = NO_BODY
  end

  if target.unwrap!.origin != first.origin
    if not body.empty?
      return Exchange.failure("the redirect to #{location} would send the body to another origin", "redirect.body")
    end

    kept = ANONYMOUS
    if proxied and target.unwrap!.scheme == "http"
      kept = kept + ["proxy-authorization"]
    end

    headers = headers.select { |header| kept.include?(header.name.downcase) }
  end

  ok(Hop(method: method, target: target.unwrap!, headers: headers, body: body))
end

private

REDIRECTS = [301, 302, 303, 307, 308]
ANONYMOUS = [
  "accept",
  "accept-encoding",
  "accept-language",
  "user-agent",
  "range",
  "if-match",
  "if-none-match",
  "if-modified-since",
  "if-unmodified-since",
  "if-range",
  "last-event-id",
]
NO_BODY = "".bytes

def next_method(method: String, status: Int) -> String
  return "GET" if status == 303 and method != "HEAD"
  return "GET" if (status == 301 or status == 302) and method == "POST"

  method
end

# A request target with no space and no control character, as std/http writes it.
def plain?(target: String) -> Bool = target.bytes.to_a.all? { |byte| byte > 32 and byte != 127 }

def without(headers: List[HTTP.Header], names: List[String]) -> List[HTTP.Header]
  headers.select { |header| not names.include?(header.name.downcase) }
end
