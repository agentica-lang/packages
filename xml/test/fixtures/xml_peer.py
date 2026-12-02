"""The peer of the reader's differential test: random documents, and what expat makes of each.

Usage: python3 -I xml_peer.py SEED COUNT

It prints one JSON line per document, {"doc": TEXT, "tree": TREE}, where TREE is null when expat refuses the
document, else [name, [[attribute, value], ...], [child, ...]], a child being a text or such a list, with adjacent
texts joined. expat (the standard library's, at the version Python links) is the reference, with the rules of the
package on top, for a reader with `allow_doctype`. A DOCTYPE is skipped, so a document is refused when its internal
subset declares an entity or attributes, when expat skips an entity (one the DTD would declare), or when a literal
of the DOCTYPE holds a `<`. A document is also refused when it has an encoding other than UTF-8 (Python lends expat
its codecs, which take aliases such as UTF8), or a name of an element or an attribute that is not one or two NCNames
joined by a colon (the writer's rule; the peer checks the colons and the first character of each part). expat reads
each document twice: in namespace mode, which decides whether the prefixes are declared and bound as Namespaces in
XML says (its separator, `|`, is in no generated value, since expat refuses a namespace name that holds it), and
then without namespaces, for the tree with its prefixed names, as the reader keeps them. XML 1.0 fifth edition names
past ASCII, which the reader allows and expat (fourth edition) does not, are not generated. Only the standard
library is used.
"""

import json
import random
import re
import sys
import xml.parsers.expat

NAMES = ["a", "b", "item", "x:e", "y:k", "é", "_n", "n-1", "n.2", "xml:e"]
# Prefixes that only some elements declare (`xmlns:z`, `xmlns:p`): good below such an element, bad elsewhere.
SCOPED = ["z:e", "p:e", "z:k", "p:k"]
TEXTS = ["", " ", "plain", "a&amp;b", "&lt;&gt;&quot;&apos;", "&#65;&#x1F600;", "\r\n", "\r", "\t", "]]", "é✓",
         "&#13;", "&#10;", "]>"]
VALUES = ["v", "", "a b", "x\ty\nz\r\nw", "&amp;&#10;&#9;", "'", "\"", "urn:x", "urn:y", ">"]
EXTRAS = ["<!-- c -->", "<?pi data?>", "<![CDATA[<x>&amp;]]>", "<![CDATA[]]>", "<!---->", "<!-- <a> < -->",
          "<?pi a<b <c>?>", "<![CDATA[<<]]]]>"]
DOCTYPES = ["", "<!DOCTYPE a>\n", '<!DOCTYPE rss PUBLIC "-//N//DTD RSS 0.91//EN" "http://x/rss.dtd">',
            "<!DOCTYPE a SYSTEM 'a.dtd' [ <!ELEMENT a ANY> ]>",
            '<!DOCTYPE a [<!-- ] > < --><?p ]> < ?><!ELEMENT a (#PCDATA|b)*>\n]>',
            '<!DOCTYPE a [<!ENTITY e "<]>"><!ATTLIST a k CDATA #IMPLIED>]>', '<!DOCTYPE a [<!ATTLIST a k CDATA "d">]>',
            '<!DOCTYPE a [ <!NOTATION n SYSTEM "x"> ]  >\n', "<!DOCTYPE a [<!NOTATION n PUBLIC 'p\n q'>]>",
            '<!DOCTYPE a SYSTEM "a\r\nb">', "<!DOCTYPE a [<!ELEMENT a (#PCDATA|b|c)*><!ELEMENT b (c?,(d|e)+,f*)*>]>",
            "<!DOCTYPE a [<!ELEMENT b EMPTY><!ELEMENT c ( d | e )>]>", "<!DOCTYPE a [<!ELEMENT a (#PCDATA)*>]>"]
# What makes a document wrong, each picked now and then.
BAD_NAMES = ["1a", "a:b:c", "-a", "a:1b", "a:-b", "xmlns:e"]
BAD_TEXTS = ["]]>", "&nbsp;", "&#0;", "&#xD800;", "&", "<", "&amp", "&#x110000;"]
BAD_VALUES = ["<", "&", "&x;", "http://www.w3.org/XML/1998/namespace", "http://www.w3.org/2000/xmlns/"]
BAD_DOCTYPES = ['<!DOCTYPE a [ " ]><evil/>" ]>', "<!DOCTYPE >", "<!DOCTYPE a [ garbage ]>", "<!DOCTYPE a [ ]] >",
                "<!DOCTYPE a [ <a> ]>", "<!DOCTYPE a [<!-- x", "<!DOCTYPE a SYSTEM>", "<!DOCTYPE a [<![INCLUDE[ ]]>]>",
                "<!DOCTYPE a><!DOCTYPE a>", "<!DOCTYPE a [<!ENTITY>]>", "<!DOCTYPE a [<!ELEMENT 1 EMPTY>]>",
                "<!DOCTYPE a [<!ELEMENT a:b:c EMPTY>]>", '<!DOCTYPE a [<!NOTATION 1 SYSTEM "x">]>',
                "<!DOCTYPE a [<!ELEMENT a ()>]>", "<!DOCTYPE a [<!ELEMENT a (b|)>]>",
                "<!DOCTYPE a [<!ELEMENT a (b c)>]>",
                "<!DOCTYPE a [<!ELEMENT a (b|c,d)>]>", "<!DOCTYPE a [<!ELEMENT a (#PCDATA|b)>]>",
                "<!DOCTYPE a [<!ELEMENT a (b,#PCDATA)>]>", "<!DOCTYPE a [<!ELEMENT a (b)?+>]>",
                "<!DOCTYPE a [<!ELEMENT a %m;>]>", "<!DOCTYPE a [<!ELEMENT a (b ?)>]>",
                '<!DOCTYPE a [<!NOTATION n PUBLIC "p" "s" "t">]>']
BAD_EXTRAS = ["<!-- a -- b -->", "<?xml v?>", "<!--->", "<![CDATA[x", "<!-- <a> --->", "<?pi a<b"]


def pick(rng: random.Random, good: list, bad: list) -> str:
    return rng.choice(bad) if rng.random() < 0.04 else rng.choice(good)


def element(rng: random.Random, depth: int) -> str:
    name = pick(rng, NAMES, BAD_NAMES) if rng.random() > 0.05 else rng.choice(SCOPED[:2])
    attributes = []
    if depth == 0:
        attributes = ['xmlns:x="urn:x"', "xmlns:y='urn:y'"]
    keys = ["k", "id", "x:k", "y:k", "xml:lang", "xmlns:z", "b", "xmlns"]
    if rng.random() < 0.1:
        keys.append(rng.choice(SCOPED[2:]))
    for key in rng.sample(keys, rng.randrange(3)):
        key = pick(rng, [key], ["xmlns:xml", "q:k", "xmlns:p", "xmlns:z", "b:1", "z:--"])
        quote = rng.choice(['"', "'"])
        value = pick(rng, VALUES, BAD_VALUES).replace(quote, "")
        if key.startswith("xmlns:") and value == "":
            value = pick(rng, ["urn:z"], [""])
        attributes.append(f"{key}={quote}{value}{quote}")
    head = " ".join([name] + attributes)
    if depth > 4 or rng.random() < 0.2:
        return f"<{head}/>"
    parts = []
    for _ in range(rng.randrange(4)):
        roll = rng.random()
        if roll < 0.4:
            parts.append(pick(rng, TEXTS, BAD_TEXTS))
        elif roll < 0.6:
            parts.append(pick(rng, EXTRAS, BAD_EXTRAS))
        else:
            parts.append(element(rng, depth + 1))
    return f"<{head}>{''.join(parts)}</{name}>"


def document(rng: random.Random) -> str:
    prolog = pick(rng, ["", '<?xml version="1.0"?>\n', '<?xml version="1.0" encoding="UTF-8"?>', "<!-- p -->\n",
                        "\ufeff", "\n", "<?xml version='1.0' standalone='yes'?>",
                        '<?xml version="1.0" encoding="utf-8" standalone="no" ?>', "<!-- <p> -->", "<?p <q>?>"],
                  [' <?xml version="1.0"?>', '<?xml version="1.0" standalone="yes" encoding="UTF-8"?>',
                   '<?xml encoding="UTF-8"?>', "<?xml version='1.0'?><?xml version='1.0'?>"])
    doctype = pick(rng, DOCTYPES, BAD_DOCTYPES) if rng.random() < 0.3 else ""
    epilog = pick(rng, ["", "\n", "<!-- e -->", "<?e?>", "<!--<-->"], ["x", "<b/>", "<!--<"])
    text = prolog + doctype + element(rng, 0) + epilog
    if rng.random() < 0.05:
        cut = rng.randrange(len(text))
        text = text[:cut] + rng.choice(["<", "&", "", ">", "\"", "</a>"]) + text[cut + 1:]
    return text


def tree(text: str):
    checker = xml.parsers.expat.ParserCreate(namespace_separator="|")
    checker.SkippedEntityHandler = lambda name, _parameter: None
    try:
        checker.Parse(text.encode("utf-8"), True)
    except xml.parsers.expat.ExpatError:
        return None

    parser = xml.parsers.expat.ParserCreate()
    bad = []
    parser.SkippedEntityHandler = lambda name, _parameter: bad.append(name)
    parser.EntityDeclHandler = lambda name, *_args: bad.append(name)
    parser.AttlistDeclHandler = lambda name, *_args: bad.append(name)
    # The reader cuts the text at `<` first, so it refuses a `<` in a literal of the DOCTYPE.
    parser.StartDoctypeDeclHandler = lambda _name, system, public, _subset: bad.extend(
        [literal for literal in [system, public] if literal and "<" in literal])
    parser.NotationDeclHandler = lambda _name, _base, system, public: bad.extend(
        [literal for literal in [system, public] if literal and "<" in literal])
    parser.XmlDeclHandler = lambda _version, encoding, _standalone: bad.extend(
        [encoding] if encoding and encoding.lower() != "utf-8" else [])
    parser.ordered_attributes = True
    root = ["", [], []]
    stack = [root]

    def start(name, attributes):
        for qualified in [name] + attributes[0::2]:
            parts = qualified.split(":")
            if len(parts) > 2 or "" in parts or any(part[0] in "0123456789-." for part in parts if part):
                bad.append(qualified)
        node = [name, [[attributes[i], attributes[i + 1]] for i in range(0, len(attributes), 2)], []]
        stack[-1][2].append(node)
        stack.append(node)

    def end(_name):
        stack.pop()

    def data(chunk):
        if len(stack) == 1:
            return
        children = stack[-1][2]
        if children and isinstance(children[-1], str):
            children[-1] += chunk
        else:
            children.append(chunk)

    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.CharacterDataHandler = data
    try:
        parser.Parse(text.encode("utf-8"), True)
    except xml.parsers.expat.ExpatError:
        return None
    # With an external DTD, expat reads an unknown entity in an attribute value as one the DTD may declare.
    if re.search(r"&(?!(?:amp|lt|gt|quot|apos);|#)[^\s&<;]*;", text):
        return None
    return None if bad else root[2][0]


def main() -> None:
    rng = random.Random(int(sys.argv[1]))
    for _ in range(int(sys.argv[2])):
        text = document(rng)
        sys.stdout.write(json.dumps({"doc": text, "tree": tree(text)}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
