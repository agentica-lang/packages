"""A model of the rule of the tracker (src/confirms.agc), for test/confirms_test.agc: standard library only. It is written
apart from the tracker, with plain dicts, to see that both settle the same numbers the same way. It is a model of the
tracker's rule, not a check against RabbitMQ.

Each argument is a sequence of events separated by commas: P (a publish that is not mandatory, key k1), M1 and M2 (a
mandatory publish with the key k1 or k2), A<n> and N<n> (an ack and a nack of the number n), AM<n> and NM<n> (the same
with `multiple`), R<n> and S<n> (the return of the message of the publish n, which names n in its header, with the key
k1 or k2). A message with a key can be routed (no return) or not (a return) as the sequence says, so a return joins the
number in the header, not the lowest one with the key. For each event it prints `ok` or `err`, and
the outcomes that the event settled (n:A, n:N or n:R for a returned message that was acked), one line for each event,
and then a line `end` with the numbers that are still outstanding. A line `--` closes a sequence.
"""

import sys


def run(events):
    last = 0
    outstanding = {}
    lines = []
    for event in events:
        settled = []
        ok = True
        if event == "P":
            last += 1
            outstanding[last] = {"mandatory": False, "key": "k1", "returned": False}
        elif event in ("M1", "M2"):
            last += 1
            outstanding[last] = {"mandatory": True, "key": "k" + event[1], "returned": False}
        elif event[0] in ("R", "S"):
            number = int(event[1:])
            key = "k1" if event[0] == "R" else "k2"
            entry = outstanding.get(number)
            if entry and entry["mandatory"] and entry["key"] == key and not entry["returned"]:
                entry["returned"] = True
            else:
                ok = False
        else:
            multiple = event[1] == "M"
            number = int(event[2:] if multiple else event[1:])
            if number > last:
                ok = False
            elif multiple:
                covered = [n for n in sorted(outstanding) if n <= number]
            elif number in outstanding:
                covered = [number]
            else:
                ok = False
            if ok:
                for n in covered:
                    returned = outstanding.pop(n)["returned"]
                    settled.append("%d:%s" % (n, "N" if event[0] == "N" else "R" if returned else "A"))
        lines.append(("ok " if ok else "err ") + " ".join(settled))
    lines.append("end " + ",".join(str(n) for n in sorted(outstanding)))
    return lines


for argument in sys.argv[1:]:
    for line in run(argument.split(",")):
        print(line.rstrip())
    print("--")
