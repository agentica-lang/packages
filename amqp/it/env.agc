## The broker of the Docker tests: `make -C amqp it` starts it and sets `AMQP_TEST_URL`. A test that finds no broker
## fails, since a skipped test is a green run that tested nothing.

import Amqp from "../src/amqp"
import URI from "std/uri"

## The URL of the broker, with the login that its run made.
def broker() -> Result[Amqp.Url]
  text = System.env("AMQP_TEST_URL").unwrap_or("")
  return error("AMQP_TEST_URL is not set: run these tests with `make -C amqp it`") if text.empty?

  Amqp.parse_url(text)
end

## The text of a URL, for `Amqp.connect`: the parts are percent-encoded and the options are not kept.
def show(url: Amqp.Url) -> String = show_on(url, url.host, url.port)

## The same, for the broker as reached on `host` and `port` (through a proxy).
def show_on(url: Amqp.Url, host: String, port: Int) -> String
  login = "#{URI.encode_uri_component(url.user)}:#{URI.encode_uri_component(url.password)}"
  "amqp://#{login}@#{host}:#{port}/#{URI.encode_uri_component(url.vhost)}"
end

## A name that no other run or test uses.
def unique(prefix: String) -> String = "#{prefix}-#{OpenSSL.Random.hex(6)}"

## `ok`, or the kind and the code of the error (`amqp.auth some(403)`).
def outcome[T](result: Result[T]) -> String
  case result
    ok(_) -> "ok"
    error(e) -> "#{e.kind} #{e.code}"
  end
end
