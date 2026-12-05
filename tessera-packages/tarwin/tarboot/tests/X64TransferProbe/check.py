#!/usr/bin/env python3
"""Judge one run of the x64 transfer probe (run.sh).

check.py <console file> <QEMU monitor socket> <processors> <4|5>
"""
import re
import socket
import sys
import time

console, monitor, processors = sys.argv[1], sys.argv[2], int(sys.argv[3])
five = sys.argv[4] == "5"
values = {}
flags = set()
for line in open(console, errors="replace"):
    line = line.strip()
    found = re.match(r"X64-PROBE ([a-z0-9-]+)=([0-9a-f]{16})$", line)
    if found:
        values.setdefault(found.group(1), []).append(int(found.group(2), 16))
    elif line.startswith("X64-PROBE "):
        flags.add(line[len("X64-PROBE "):])


def need(condition, what):
    if not condition:
        sys.exit("check.py: " + what)


def one(name):
    need(name in values, "the probe did not print " + name)
    return values[name][0]


need("DONE" in flags, "the stand-in kernel was not reached")
need(one("processors") == processors, "the inventory does not have every processor")
need(one("reported") == processors, "not every processor reported its evidence")
others = values.get("application-processor", [])
need(len(set(others)) == processors - 1, "application processors are not distinct")
need(one("kernel-rdi") == one("tbib"), "rdi is not the boot information block")
need(one("kernel-cr3") == one("cr3"), "the kernel was not entered on the map checked")
need(one("cr3") != one("before-cr3"), "still on the map tarboot was started on")
deep = one("before-cr4") & (1 << 12) != 0
need(deep == five, "the probe did not start from the paging depth asked for")
need(one("forced-cr4") & (1 << 7) != 0, "the probe did not engage global paging before the switch")
need(one("kernel-cr4") & (1 << 12) == 0, "five-level paging is still on")
need(one("kernel-cr4") & (1 << 7) == 0, "firmware global translations were not evicted")
need({"firmware-exited", "processors-held", "entry-state-valid"} <= flags, "a step is missing")

# What the machine itself says of each processor.
link = socket.socket(socket.AF_UNIX)
link.connect(monitor)
link.settimeout(5)
link.sendall(b"info registers -a\n")
time.sleep(1)
link.sendall(b"info version\n")
text = b""
try:
    while b"info version" not in text or not text.rstrip().endswith(b"(qemu)"):
        piece = link.recv(65536)
        if not piece:
            break
        text += piece
except socket.timeout:
    pass
text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", text.decode(errors="replace"))
blocks = re.split(r"CPU#(\d+)", text)
state = {int(blocks[i]): blocks[i + 1] for i in range(1, len(blocks) - 1, 2)}
need(len(state) == processors, "the monitor did not list every processor")
running = 0
for number, registers in state.items():
    instruction = int(re.search(r"[RE]IP=([0-9a-f]+)", registers).group(1), 16)
    cr0 = int(re.search(r"CR0=([0-9a-f]+)", registers).group(1), 16)
    if cr0 & 1:
        running += 1
        cr3 = int(re.search(r"CR3=([0-9a-f]+)", registers).group(1), 16)
        need(cr3 == one("cr3"), "the running processor is not on tarboot's map")
    else:
        need(instruction == 0xFFF0, "processor %d is not at its reset vector" % number)
need(running == 1, "%d processors are running, not one" % running)
print("check.py: %d processors reported; kernel entered with rdi = TBIB on tarboot's map%s; "
      "%d processors held at reset"
      % (processors, " (from five-level paging)" if deep else "",
         processors - 1))
