"""An independent writer of the content header, for test/content_test.agc: standard library only. Each argument is
MASK:SIZE:PROFILE (bit k of MASK is the property k of the basic class, 0 being content-type; SIZE is the size of the
body; PROFILE picks the values), and each line printed is the payload of the header frame, in hex."""

import struct
import sys

CLASS_BASIC = 60


def shortstr(text):
    raw = text.encode("utf-8")
    assert len(raw) < 256
    return struct.pack(">B", len(raw)) + raw


def longstr(raw):
    return struct.pack(">I", len(raw)) + raw


def table(entries):
    body = b"".join(shortstr(key) + value for key, value in entries)
    return struct.pack(">I", len(body)) + body


def field_string(text):
    return b"S" + longstr(text.encode("utf-8"))


def headers():
    nested = table([("a", field_string("b"))])
    items = b"I" + struct.pack(">i", 1) + field_string("x")
    return table(
        [
            ("flag", b"t" + struct.pack(">B", 1)),
            ("small", b"I" + struct.pack(">i", -5)),
            ("big", b"l" + struct.pack(">q", 2**40)),
            ("text", field_string("text")),
            ("nested", b"F" + nested),
            ("list", b"A" + longstr(items)),
            ("when", b"T" + struct.pack(">Q", 1700000000)),
            ("nothing", b"V"),
        ]
    )


# The bytes of each property, in the order of the specification. Profile 1: the edges of a short string (empty, 255
# bytes, multi-byte UTF-8) and of the octets; profile 2: a priority of 255.
def properties(profile):
    edge = profile == 1
    return [
        shortstr("" if edge else "text/plain"),
        shortstr("ñ€😀" if edge else "gzip"),
        headers(),
        struct.pack(">B", 1 if edge else 2),
        struct.pack(">B", (9, 0, 255)[profile]),
        shortstr("x" * 255 if edge else "c-1"),
        shortstr("é" * 127 if edge else "reply.q"),
        shortstr("60000"),
        shortstr("m-1"),
        struct.pack(">Q", 1700000000),
        shortstr("t"),
        shortstr("guest"),
        shortstr("app"),
        shortstr("cl"),
    ]


def header(mask, size, profile):
    flags = 0
    payload = b""
    for index, encoded in enumerate(properties(profile)):
        if mask >> index & 1:
            flags |= 1 << (15 - index)
            payload += encoded
    return struct.pack(">HHQH", CLASS_BASIC, 0, size, flags) + payload


for argument in sys.argv[1:]:
    mask, size, profile = argument.split(":")
    print(header(int(mask), int(size), int(profile)).hex())
