#!/usr/bin/env python3
"""Judge one run of the rv64 transfer probe (run.sh).

check.py <console file> <harts> <grantable|unavailable>
"""
import re
import sys

console, harts, integrity = sys.argv[1], int(sys.argv[2]), sys.argv[3]
values = {}
flags = set()
for line in open(console, errors="replace"):
    line = line.strip()
    found = re.match(r"RV64-PROBE ([a-z0-9-]+)=([0-9a-f]{16})$", line)
    if found:
        values.setdefault(found.group(1), []).append(int(found.group(2), 16))
    elif line.startswith("RV64-PROBE "):
        flags.add(line[len("RV64-PROBE "):])


def need(condition, what):
    if not condition:
        sys.exit("check.py: " + what)


def one(name):
    need(name in values, "the probe did not print " + name)
    return values[name][0]


need("DONE" in flags, "the stand-in kernel was not reached")
need(one("harts") == harts, "the inventory does not have every hart")
need(one("reported") == harts, "not every hart reported its evidence")
need(len(set(values.get("hart", []))) == harts, "the harts reported are not distinct")
need(one("boot-hart") in values["hart"], "the boot hart is not in the inventory")
# Six evidence words a hart: three of extensions, SBI version, paging modes,
# vlenb. Every hart read a vector length itself, and all read the same.
words = values.get("evidence", [])
need(len(words) == 6 * harts, "a hart's evidence is incomplete")
lengths = {words[6 * hart + 5] for hart in range(harts)}
need(len(lengths) == 1 and 0 not in lengths, "the harts did not each read one vector length")
# Every hart asked its own firmware about landing pads and shadow stacks:
# 1 when firmware will grant the feature, 0 when nothing can switch it on.
expected = {"grantable": 1, "unavailable": 0}[integrity]
for name in ("landing-pads", "shadow-stacks"):
    need(values.get(name, []) == [expected] * harts,
         "not every hart reported %s as %s" % (name, integrity))
need(one("kernel-a0") == one("boot-hart"), "a0 is not the boot hart")
need(one("kernel-a1") == one("tbib"), "a1 is not the boot information block")
need(one("kernel-satp") == 0, "translation is on at kernel entry")
need(one("kernel-interrupts") == 0, "interrupts are on at kernel entry")
need(one("kernel-hs-mode") == 1, "the kernel was not entered in HS-mode")
need({"firmware-exited", "harts-held", "entry-state-valid"} <= flags, "a step is missing")
print("check.py: %d harts reported (vlenb %d); kernel entered in HS-mode with a0 = hart %d, "
      "a1 = TBIB, satp = 0 (firmware ran at satp %#x); %d harts stopped"
      % (harts, lengths.pop(), one("boot-hart"), one("started-satp"), harts - 1))
