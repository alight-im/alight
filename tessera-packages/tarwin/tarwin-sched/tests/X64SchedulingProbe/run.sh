#!/bin/sh
# Execute the scheduling probe on QEMU: kernel threads that never yield run
# under the scheduler, preempted only by the one-shot timer it programs
# (Tarwin sections 12 and 17.2).
#
# QEMU's emulated CPUs have no TSC-deadline timer, so the run needs hardware
# virtualization; without it nothing is executed and the script exits 77.
# Time is then the host's, not counted in instructions as in the aarch64 and
# rv64 probes; the probe's clock leaves out the time the host reports as
# stolen from the guest, and the script exits 77 on a host that does not
# report it. Set TARWIN_PROBE_OUT to keep the image and the log.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ ! -w /dev/kvm ]; then
  echo "x64 scheduling probe: no KVM, not executed" >&2
  exit 77
fi
if [ -n "${TARWIN_PROBE_OUT:-}" ]; then
  out=$TARWIN_PROBE_OUT
  mkdir -p "$out"
else
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT HUP INT TERM
fi

sh "$here/build.sh" "$out"

boot() { # the -cpu argument; leaves QEMU's exit status in $status
  status=0
  : >"$out/uart"
  timeout 180s qemu-system-x86_64 \
    -accel kvm -cpu "$1" -smp 1 -m 256 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart" \
    -kernel "$out/scheduling-probe.elf" \
    >"$out/qemu.log" 2>&1 || status=$?
}

# A CPU without the crystal ratio of CPUID leaf 15H reports no rate through
# KVM unless the machine is given one. The host's own rate keeps the guest
# counter unscaled, and a wrong one cannot pass, because the probe holds the
# rate to the power-management timer.
#
# When this host is itself a virtual machine, the hypervisor above it takes
# its processors away too, and that time reaches the guest as nothing but a
# longer interval: KVM here cannot report what it never saw. A run that
# fails while that happened says nothing about the scheduler, so it is run
# again, a bounded number of times; a run that fails while the host lost no
# time is a failure at once.
outer_stolen() { awk '$1 == "cpu" { print $9; exit }' /proc/stat; }
cpu=host,tsc-deadline=on,x2apic=on
rated=no
attempt=1
while :; do
  before=$(outer_stolen)
  boot "$cpu"
  [ "$status" -eq 33 ] && break
  if [ "$rated" = no ] && grep -Fx 'FAIL ah' "$out/uart" >/dev/null; then
    if [ -r /sys/devices/system/cpu/cpu0/tsc_freq_khz ]; then
      khz=$(cat /sys/devices/system/cpu/cpu0/tsc_freq_khz)
    else
      khz=$(awk '/^cpu MHz/ { printf "%d", $4 * 1000; exit }' /proc/cpuinfo)
    fi
    cpu="$cpu,tsc-frequency=$((khz * 1000))"
    rated=yes
    continue
  fi
  grep -Fx 'FAIL ao' "$out/uart" >/dev/null && break
  [ "$attempt" -lt 5 ] && [ "$(outer_stolen)" != "$before" ] || break
  cat "$out/uart"
  echo "x64 scheduling probe: attempt $attempt failed while this host's own hypervisor took time from it" >&2
  attempt=$((attempt + 1))
done
cat "$out/qemu.log"
if grep -Fx 'FAIL ao' "$out/uart" >/dev/null; then
  echo "x64 scheduling probe: the host reports no stolen time, not executed" >&2
  exit 77
fi
cat "$out/uart"
if [ "$status" -ne 33 ]; then
  echo "qemu scheduling probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-SCHEDULING' "$out/uart" >/dev/null

echo "x64 scheduling: threads ran under the scheduler on its one-shot timer"
