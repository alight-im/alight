#!/bin/sh
# Build the initramfs of the Linux boot test from a static busybox on PATH:
#   make-initrd.sh <output.cpio.gz> [<kernel modules directory>]
# The entropy test needs the kernel's virtio-rng driver: built in, or as a
# module (virtio-rng.ko) found under the modules directory given, which is
# that of the kernel the test boots; the socket test needs its virtio
# socket transport the same way (vsock.ko, vmw_vsock_virtio_transport_common.ko,
# vmw_vsock_virtio_transport.ko), and the folder test its virtio-fs driver
# (virtiofs.ko, with FUSE built in), and the input test its virtio-input
# driver (virtio_input.ko, with evdev built in). The disk test and the socket test need a C
# compiler that links statically, for zero-range.c and vsock.c, the folder
# window test one for map-file.c, and the input test one for input-watch.c.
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
# A script that does not parse runs until its first error and then leaves
# the guest without an init: refuse to pack one.
"$busybox" sh -n "$here/init"
cp "$here/init" "$work/init"
cp "$here/lease" "$work/lease"
chmod +x "$work/init" "$work/lease"
if [ $# -ge 2 ]; then
  for name in virtio-rng vsock vmw_vsock_virtio_transport_common vmw_vsock_virtio_transport virtiofs virtio_input; do
    module=$(find "$2" -name "$name.ko" | head -n 1)
    if [ -n "$module" ]; then
      mkdir -p "$work/modules"
      cp "$module" "$work/modules/$name.ko"
    fi
  done
fi
# The disk test's zeroing tool, where there is a compiler to build it with.
if command -v cc >/dev/null 2>&1; then
  cc -static -Os -o "$work/bin/zero-range" "$here/zero-range.c" || rm -f "$work/bin/zero-range"
  cc -static -Os -o "$work/bin/vsock" "$here/vsock.c" || rm -f "$work/bin/vsock"
  cc -static -Os -o "$work/bin/map-file" "$here/map-file.c" || rm -f "$work/bin/map-file"
  cc -static -Os -o "$work/bin/input-watch" "$here/input-watch.c" || rm -f "$work/bin/input-watch"
fi
(cd "$work" && find . | cpio -o -H newc 2>/dev/null | gzip) > "$out"
