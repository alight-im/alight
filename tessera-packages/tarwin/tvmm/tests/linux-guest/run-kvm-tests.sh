#!/bin/sh
# Run tvmm's hardware-validated Linux guest suite on a Linux x86-64 host
# with KVM (milestone W8): every linuxGuest test, the KVM call-gate tests,
# and, where the host's KVM offers nested VMX, the boot of the same guest on
# Tarwin's own Intel run path through the VMX machine monitor.
#
#   sh run-kvm-tests.sh [extra swift test filter words...]
#
# Inputs the script prepares once in a work directory (default
# /tmp/tvmm-kvm-tests, TVMM_KVM_WORK overrides it):
#   initrd.cpio.gz  the guest initramfs of make-initrd.sh, with the running
#                   kernel's virtio modules where they are not built in
#   vmlinuz         a kernel with virtio-pci, virtio-console, virtio-blk and
#                   virtio-net built in: TVMM_LINUX_KERNEL when already set,
#                   otherwise the running kernel's own image
#   monitor.elf     the VMX machine monitor of tarwin-hv/tests/VMXMachine,
#                   built when /dev/kvm offers nested VMX
#
# Everything is incremental: what is already there is reused, so the script
# is the way the suite is run again after a change.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tvmm=$(cd "$here/../.." && pwd)
work=${TVMM_KVM_WORK:-/tmp/tvmm-kvm-tests}
mkdir -p "$work"

[ -e /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ] || {
  echo "run-kvm-tests: /dev/kvm is not usable by this user" >&2
  exit 2
}

# The guest kernel: the one named, or the host's own. Host boot images are
# often readable only by root; copy through sudo only when reading fails.
kernel=${TVMM_LINUX_KERNEL:-}
if [ -z "$kernel" ]; then
  kernel="$work/vmlinuz"
  if [ ! -f "$kernel" ]; then
    for candidate in "/boot/vmlinuz-$(uname -r)" /boot/vmlinuz; do
      if [ -r "$candidate" ]; then
        cp "$candidate" "$kernel" && break
      elif [ -f "$candidate" ] && sudo -n cp "$candidate" "$kernel" 2>/dev/null; then
        sudo -n chmod a+r "$kernel" 2>/dev/null || true
        break
      fi
    done
  fi
fi
[ -f "$kernel" ] && [ -r "$kernel" ] || {
  echo "run-kvm-tests: no usable kernel image; set TVMM_LINUX_KERNEL" >&2
  exit 2
}

# The initramfs carries the virtio drivers the kernel has as modules. The
# running kernel's modules directory answers for the host's own image.
initrd=${TVMM_LINUX_INITRD:-}
if [ -z "$initrd" ]; then
  initrd="$work/initrd.cpio.gz"
  if [ ! -f "$initrd" ]; then
    sh "$here/make-initrd.sh" "$initrd" "/lib/modules/$(uname -r)"
  fi
fi

# Tarwin's own run path, where nested VMX is on: Linux boots on the
# hypervisor's exit handling itself, not KVM's.
monitor=${TVMM_VMX_MONITOR:-}
nested=no
for parameter in /sys/module/kvm_intel/parameters/nested; do
  [ -f "$parameter" ] && case $(cat "$parameter" 2>/dev/null) in Y | y | 1) nested=yes ;; esac
done
if [ "$nested" = yes ] && [ -z "$monitor" ]; then
  monitor="$work/monitor.elf"
  if [ ! -f "$monitor" ] && command -v qemu-system-x86_64 >/dev/null 2>&1; then
    (cd "$tvmm/../tarwin-hv/tests/VMXMachine" && nice -n 10 sh build.sh "$work") || {
      echo "run-kvm-tests: the VMX monitor did not build; its tests stay skipped" >&2
      monitor=
    }
  fi
fi

# Swift Testing's filter matches unanchored: name the prefixes literally.
filter='linuxGuest|kvmGate|kvmStopped|kvmMemory|vmxRunPath'
if [ $# -ge 1 ]; then
  filter="$1"
fi
echo "run-kvm-tests: kernel $kernel, initrd $initrd${monitor:+, monitor $monitor}"
cd "$tvmm"
export TVMM_LINUX_KERNEL="$kernel" TVMM_LINUX_INITRD="$initrd"
if [ -n "$monitor" ]; then
  export TVMM_VMX_MONITOR="$monitor"
fi
nice -n 10 swift test -j 2 --filter "$filter"
