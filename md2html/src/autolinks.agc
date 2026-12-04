## GFM bare autolinks (`www.` addresses, `http://` and `https://` URLs, email addresses), found in the text that the
## other inline constructs leave, as GFM reads them after the inline parsing. Each text is scanned once: the scan
## keeps the domain it read last and how far it read the local part of an email.

import Ast from "ast"

## Whether `text` may hold a bare autolink at all.
def candidates?(text: String) -> Bool = text.include?("@") or text.include?("www.") or text.include?("://")

## The texts of a span as inlines, with the bare autolinks of each loud run of texts as links. A quiet text (raw HTML,
## shown as text) is never scanned and ends the run before it. `lead` tells whether what comes before the texts lets
## a URL start at the first of them: the start of a line, a space or one of `*_~(`.
def inlines(texts: List[String], quiet: List[Bool], lead: Bool) -> List[Ast.Inline]
  out: List[Ast.Inline] = []
  pending: List[String] = []
  starts = lead
  i = 0
  while i < texts.size
    if quiet[i]
      pending = pending.push(texts[i])
      starts = boundary?(texts[i].at(texts[i].length - 1))
      i += 1
      next
    end

    run: List[String] = []
    while i < texts.size and !quiet[i]
      run = run.push(texts[i])
      i += 1
    end

    text = run.join("")
    chars = text.split("")
    scan = scanner(text, starts)
    pos = 0
    while scan.enabled and pos < chars.size
      found = find(scan, chars, pos)
      scan = found.scanner
      case found.link
        some(link) ->
          pending = pending.push(slice(chars, pos, link.start))
          out = text_item(out, pending)
          out = out.push(Ast.Inline.Link(link.dest, "", [Ast.Inline.Text(link.label)]))
          pending = []
          pos = link.stop
        none -> break
      end
    end

    pending = pending.push(slice(chars, pos, chars.size))
    starts = boundary?(chars[chars.size - 1])
  end

  text_item(out, pending)
end

private

TRAILING = "?!.,:*_~"
LOCAL = ".-_+"
MAILTO = ["m", "a", "i", "l", "t", "o", ":"]
XMPP = ["x", "m", "p", "p", ":"]

struct Scanner
  enabled: Bool
  email: Bool
  email_until: Int = 0
  lead: Bool
  domain: Domain
end

struct Link
  start: Int
  stop: Int
  dest: String
  label: String
end

struct Found
  scanner: Scanner
  link: Optional[Link] = none
end

struct Host
  stop: Int
  dot: Int
  gap: Int
  underscore: Int
end

struct Domain
  start: Int
  end_run: Int
  full: Host
  trimmed: Host
end

def text_item(out: List[Ast.Inline], pending: List[String]) -> List[Ast.Inline]
  text = pending.join("")
  return out if text.empty?

  out.push(Ast.Inline.Text(text))
end

def slice(chars: List[String], from: Int, to: Int) -> String = (from...to).map { |i| chars[i] }.join("")

def scanner(text: String, lead: Bool) -> Scanner
  email = text.include?("@")
  web = text.include?("www.") or text.include?("://")
  Scanner(enabled: email or web, email: email, lead: lead, domain: empty_domain())
end

# The first link that starts at `from` or after. A URL starts at the start of the text when `lead` says so, after a
# space or after one of `*_~(`; an email starts where its local part starts, after any character that cannot be in it.
def find(state: Scanner, chars: List[String], from: Int) -> Found
  scan = state
  for i in from...chars.size
    at_boundary = (i == 0 and scan.lead) or (i > 0 and boundary?(chars[i - 1]))
    if at_boundary
      url = find_url(scan, chars, i)
      scan = url.scanner
      return url if url.link.some?
    end

    if scan.email and i >= scan.email_until and local?(chars[i])
      email = find_email(scan, chars, i)
      scan = email.scanner
      return email if email.link.some?
    end
  end

  Found(scanner: scan)
end

def empty_domain() -> Domain
  empty = Host(stop: 0, dot: -1, gap: -1, underscore: -1)
  Domain(start: 0, end_run: 0, full: empty, trimmed: empty)
end

def find_url(scan: Scanner, chars: List[String], from: Int) -> Found
  prefix = url_prefix(chars, from)
  return Found(scanner: scan) if prefix.empty?

  host = from
  prepend = "http://"
  if prefix != "www."
    host = from + prefix.length
    prepend = ""
  end

  return Found(scanner: scan) if host >= chars.size

  labels = domain(scan.domain, chars, host)
  next_scan = scan.with(domain: labels)
  stop = url_end(labels, chars, host)
  return found(next_scan, chars, from, stop, prepend) if stop > host

  Found(scanner: next_scan)
end

# An XMPP address, which GFM links, is a scheme that links are never written to: it stays text, resource included,
# and no email is read inside it.
def find_email(scan: Scanner, chars: List[String], from: Int) -> Found
  local = from
  prefix = "mailto:"
  xmpp = false
  if starts?(chars, from, MAILTO)
    local += MAILTO.size
    prefix = ""
  elsif starts?(chars, from, XMPP)
    local += XMPP.size
    xmpp = true
  end

  at = local
  while at < chars.size and local?(chars[at])
    at += 1
  end

  next_scan = scan.with(email_until: at)
  return Found(scanner: next_scan) if at == local or at + 1 >= chars.size or chars[at] != "@"

  labels = domain(scan.domain, chars, at + 1)
  next_scan = next_scan.with(domain: labels)
  stop = email_end(labels, chars, at + 1)
  return Found(scanner: next_scan.with(email_until: resource_end(chars, stop))) if xmpp and stop > at
  return found(next_scan, chars, from, stop, prefix) if stop > at

  Found(scanner: next_scan)
end

def resource_end(chars: List[String], from: Int) -> Int
  return from if from >= chars.size or chars[from] != "/"

  stop = from + 1
  while stop < chars.size and (alnum?(chars[stop]) or chars[stop] == "@" or chars[stop] == ".")
    stop += 1
  end

  stop
end

def found(scan: Scanner, chars: List[String], start: Int, stop: Int, prefix: String) -> Found
  label = slice(chars, start, stop)
  Found(scanner: scan, link: some(Link(start: start, stop: stop, dest: prefix + label, label: label)))
end

def boundary?(ch: String) -> Bool = "*_~(".include?(ch) or space?(ch)

def space?(ch: String) -> Bool
  code = ch.code
  (
    (code >= 9 and code <= 13) or
    code == 32 or
    code == 0x85 or
    code == 0xA0 or
    code == 0x1680 or
    (code >= 0x2000 and code <= 0x200A) or
    code == 0x2028 or
    code == 0x2029 or
    code == 0x202F or
    code == 0x205F or
    code == 0x3000
  )
end

def url_prefix(chars: List[String], i: Int) -> String
  return "www." if chars[i] == "w" and starts?(chars, i, ["w", "w", "w", "."])

  if (chars[i] == "h" or chars[i] == "H") and starts_folded?(chars, i, ["h", "t", "t", "p"])
    return "http://" if starts?(chars, i + 4, [":", "/", "/"])

    return "https://" if starts_folded?(chars, i + 4, ["s", ":", "/", "/"])
  end

  ""
end

def starts?(chars: List[String], at: Int, prefix: List[String]) -> Bool
  at + prefix.size <= chars.size and (0...prefix.size).all? { |i| chars[at + i] == prefix[i] }
end

def starts_folded?(chars: List[String], at: Int, prefix: List[String]) -> Bool
  at + prefix.size <= chars.size and (0...prefix.size).all? { |i| chars[at + i].downcase == prefix[i] }
end

def domain(cached: Domain, chars: List[String], start: Int) -> Domain
  return cached if start >= cached.start and start < cached.end_run

  end_run = start
  while end_run < chars.size and (alnum?(chars[end_run]) or ".-_".include?(chars[end_run]))
    end_run += 1
  end

  stop = end_run
  while stop > start and chars[stop - 1] == "."
    stop -= 1
  end

  full = labels(chars, start, stop)
  trimmed = full
  if stop > start and chars[stop - 1] == "_" and punctuation_tail?(chars, end_run)
    while stop > start and "._".include?(chars[stop - 1])
      stop -= 1
    end

    trimmed = labels(chars, start, stop)
  end

  Domain(start: start, end_run: end_run, full: full, trimmed: trimmed)
end

def labels(chars: List[String], start: Int, stop: Int) -> Host
  dot = -1
  previous_dot = -1
  gap = -1
  underscore = -1
  for i in start...stop
    case chars[i]
      "." ->
        if dot == i - 1
          gap = dot
        end

        previous_dot = dot
        dot = i
      "_" -> underscore = i
      _ -> nil
    end
  end

  if underscore <= previous_dot
    underscore = -1
  end

  Host(stop: stop, dot: dot, gap: gap, underscore: underscore)
end

def punctuation_tail?(chars: List[String], from: Int) -> Bool
  i = from
  while i < chars.size and !space?(chars[i]) and chars[i] != "<"
    ch = chars[i]
    if ch == "&"
      first = i + 1
      i = first
      while i < chars.size and alnum?(chars[i])
        i += 1
      end

      return false if i == first or i >= chars.size or chars[i] != ";"
    elsif ch != ")" and !TRAILING.include?(ch)
      return false
    end

    i += 1
  end

  true
end

def email_end(domain: Domain, chars: List[String], start: Int) -> Int
  host = domain.full
  return start - 1 if !valid_domain?(host, chars, start) or !alnum?(chars[host.stop - 1])

  host.stop
end

def valid_domain?(host: Host, chars: List[String], start: Int) -> Bool
  host.dot > start and host.gap < start and chars[start] != "."
end

def url_end(domain: Domain, chars: List[String], start: Int) -> Int
  host = domain.trimmed
  return start if !valid_domain?(host, chars, start) or host.underscore >= start
  return host.stop if host.stop < domain.full.stop

  stop = domain.end_run
  balance = 0
  while stop < chars.size and chars[stop] != "<" and !space?(chars[stop])
    ch = chars[stop]
    if ch == ")"
      balance += 1
    elsif ch == "("
      balance -= 1
    end

    stop += 1
  end

  while stop > host.stop
    ch = chars[stop - 1]
    if TRAILING.include?(ch)
      stop -= 1
    elsif ch == ")" and balance > 0
      balance -= 1
      stop -= 1
    elsif ch == ";"
      entity = stop - 1
      while entity > host.stop and alnum?(chars[entity - 1])
        entity -= 1
      end

      break if entity == stop - 1 or entity <= host.stop or chars[entity - 1] != "&"

      stop = entity - 1
    else
      break
    end
  end

  stop
end

def local?(ch: String) -> Bool = alnum?(ch) or LOCAL.include?(ch)

def alnum?(ch: String) -> Bool
  code = ch.code
  (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
end
