#!/bin/sh
# Build the initramfs of the Linux boot test from a static busybox on PATH:
#   make-initrd.sh <output.cpio.gz>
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
(cd "$work" && find . | cpio -o -H newc 2>/dev/null | gzip) > "$out"
