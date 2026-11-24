#!/bin/sh
# Build the initramfs of the Linux boot test from a static busybox on PATH:
#   make-initrd.sh <output.cpio.gz> [<kernel modules directory>]
# The entropy test needs the kernel's virtio-rng driver: built in, or as a
# module (virtio-rng.ko) found under the modules directory given, which is
# that of the kernel the test boots. The disk test needs a C compiler that
# links statically, for zero-range.c.
# Then run the test with TVMM_LINUX_KERNEL (an x86-64 bzImage with built-in
# virtio-pci, virtio-console, virtio-blk and virtio-net) and TVMM_LINUX_INITRD set.
set -eu
out=$1
here=$(cd "$(dirname "$0")" && pwd)
busybox=$(command -v busybox)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/dev" "$work/proc" "$work/sys" "$work/tmp"
cp "$busybox" "$work/bin/busybox"
cp "$here/init" "$work/init"
cp "$here/lease" "$work/lease"
chmod +x "$work/init" "$work/lease"
if [ $# -ge 2 ]; then
  module=$(find "$2" -name virtio-rng.ko | head -n 1)
  if [ -n "$module" ]; then
    mkdir -p "$work/modules"
    cp "$module" "$work/modules/virtio-rng.ko"
  fi
fi
# The disk test's zeroing tool, where there is a compiler to build it with.
if command -v cc >/dev/null 2>&1; then
  cc -static -Os -o "$work/bin/zero-range" "$here/zero-range.c" || rm -f "$work/bin/zero-range"
fi
(cd "$work" && find . | cpio -o -H newc 2>/dev/null | gzip) > "$out"
