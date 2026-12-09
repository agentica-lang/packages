"""An independent reader and writer of the framing of the records of raft's log (src/adapters/record.agc), for
test/record_test.agc: standard library only. The body of a record is opaque to it; it checks the length, the crc and the
cut, not the entries.

    record_peer.py frame BODYHEX...   the record of each body, in hex
    record_peer.py scan STREAMHEX...  for each stream, `corrupt`, or `cut OFFSET` and the bodies of the whole records
                                      before it, in hex and separated by commas (`-` when none)
"""

import struct
import sys
import zlib

HEADER = 8
MAX_BODY = 2**24 - 1


def frame(body):
    length = struct.pack(">I", len(body))
    return length + struct.pack(">I", zlib.crc32(length + body)) + body


def whole(data, at):
    """The offset where the record at `at` ends, or None when it is not a whole record."""
    if len(data) - at < HEADER:
        return None
    length, crc = struct.unpack_from(">II", data, at)
    if length == 0 or length > MAX_BODY or length > len(data) - at - HEADER:
        return None
    body = data[at + HEADER : at + HEADER + length]
    if zlib.crc32(data[at : at + 4] + body) != crc:
        return None
    return at + HEADER + length


def scan(data):
    bodies = []
    at = 0
    while at < len(data):
        end = whole(data, at)
        if end is None:
            if any(whole(data, later) is not None for later in range(at + 1, len(data) - HEADER)):
                return "corrupt"
            break
        bodies.append(data[at + HEADER : end].hex())
        at = end
    return "cut %d %s" % (at, ",".join(bodies) or "-")


def main():
    mode, arguments = sys.argv[1], sys.argv[2:]
    for argument in arguments:
        data = bytes.fromhex(argument)
        print(frame(data).hex() if mode == "frame" else scan(data))


main()
