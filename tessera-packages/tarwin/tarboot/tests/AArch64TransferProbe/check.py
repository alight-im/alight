#!/usr/bin/env python3
"""Judge one run of the aarch64 transfer probe (run.sh).

check.py <console file> <processors> <admitted|any>
"""
import re
import sys

console, processors, admission = sys.argv[1], int(sys.argv[2]), sys.argv[3]
values = {}
flags = set()
for line in open(console, errors="replace"):
    line = line.strip()
    found = re.match(r"AARCH64-PROBE ([a-z0-9-]+)=([0-9a-f]{16})$", line)
    if found:
        values.setdefault(found.group(1), []).append(int(found.group(2), 16))
    elif line.startswith("AARCH64-PROBE "):
        flags.add(line[len("AARCH64-PROBE "):])


def need(condition, what):
    if not condition:
        sys.exit("check.py: " + what)


def one(name):
    need(name in values, "the probe did not print " + name)
    return values[name][0]


need("DONE" in flags, "the stand-in kernel was not reached")
need(one("processors") == processors, "the inventory does not have every CPU")
need(one("reported") == processors, "not every CPU reported its evidence")
cpus = values.get("cpu", [])
need(len(set(cpus)) == processors, "the CPUs reported are not distinct")
need(one("boot-cpu") in cpus, "the boot CPU is not in the inventory")
if admission == "admitted":
    need(values.get("cpu-mandatory", []) == [1] * processors,
         "a CPU does not meet the mandatory section 5.1 admission")
elif admission != "any":
    sys.exit("check.py: admission must be admitted or any")
version = one("psci-version")
need(version & 0x80000000 == 0 and (version >> 16 > 1 or (version >> 16 == 1 and version & 0xffff >= 1)),
     "PSCI is below 1.1")
need(one("kernel-x0") == one("tbib"), "x0 is not the boot information block")
need(one("tbib") & 4095 == 0, "the boot information block is not page-aligned")
need(one("kernel-currentel") == 8, "the kernel was not entered at EL2")
need(one("kernel-sctlr-el2") & 1 == 0, "EL2 translation is on at kernel entry")
need(one("kernel-daif") & 0xc0 == 0xc0, "IRQ and FIQ are not masked at kernel entry")
need({"firmware-exited", "cpus-held", "entry-state-valid"} <= flags, "a step is missing")
print("check.py: %d CPUs reported; kernel entered at EL2 with x0 = TBIB, "
      "EL2 translation off and interrupts masked; %d CPUs held off"
      % (processors, processors - 1))
