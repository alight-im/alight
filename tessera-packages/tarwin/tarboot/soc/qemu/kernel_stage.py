#!/usr/bin/env python3
"""Read the boot stage the composed Tarwin kernel published, from a running
QEMU machine, without knowing where tarboot placed the kernel.

  kernel_stage.py <record offset> <image span> <page size> <QEMU monitor socket>

The kernel publishes its stage in a word of its boot record page
(`tessera/build/tarwin-kernel`, BootRecord.swift): the mark "TARWIN" with the
stage in the low byte, 4,088 bytes into the page at <record offset> from the
image base. Both placements are random (section 7.6) and tarboot tells
nobody, so the image base is found from the boot processor itself (the one
processor running the kernel): its
program counter lies inside the image, and the base is one of the page
boundaries at most <image span> below it. The word is read through the
processor's own translation, so finding it also shows the kernel running on
its tables at its virtual base.

Prints `stage <n>` and exits 0 when a stage word is found, 1 otherwise. The
machine is stopped while it is read and runs on afterwards, so a caller may
look again.
Numbers are hexadecimal.
"""
import re
import socket
import sys

MARK = 0x5441_5257_494E_0000


class Monitor:
    def __init__(self, path):
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.settimeout(30)
        self.socket.connect(path)
        self.until_prompt()

    def until_prompt(self):
        text = b""
        while not text.endswith(b"(qemu) "):
            chunk = self.socket.recv(65536)
            if not chunk:
                break
            text += chunk
        return text.decode("ascii", "replace")

    def command(self, line):
        self.socket.sendall(line.encode() + b"\n")
        return self.until_prompt()


def main(record, span, page, path):
    monitor = Monitor(path)
    monitor.command("stop")
    try:
        return find(monitor, record, span, page)
    finally:
        monitor.command("cont")


def find(monitor, record, span, page):
    # One section per processor: "CPU#<n>", then aarch64's "PC=<hex>",
    # x64's "RIP=<hex>" or rv64's " pc       <hex>". The boot processor is
    # whichever one the firmware chose; the others sit outside the kernel.
    registers = monitor.command("info registers -a")
    counters = re.findall(
        r"CPU#(\d+)(?:(?!CPU#).)*?(?:\b(?:PC|RIP)=|^\s*pc\s+)([0-9a-fA-F]+)", registers,
        re.MULTILINE | re.DOTALL)
    if not counters:
        sys.exit("kernel_stage.py: the monitor reports no program counter")
    for processor, text in counters:
        counter = int(text, 16)
        monitor.command("cpu %s" % processor)
        base = counter & ~(page - 1)
        for _ in range(span // page + 1):
            reply = monitor.command("x /1gx %#x" % (base + record + 4088))
            word = re.search(r":\s*0x([0-9a-fA-F]{16})", reply)
            if word and int(word.group(1), 16) & ~0xFF == MARK:
                print("boot processor at %#x" % counter)
                print("image base %#x" % base)
                print("stage %d" % (int(word.group(1), 16) & 0xFF))
                return 0
            if base < page:
                break
            base -= page
    print("no stage word within %#x below any processor's program counter" % span)
    return 1


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    sys.exit(main(int(sys.argv[1], 16), int(sys.argv[2], 16), int(sys.argv[3], 16), sys.argv[4]))
