#!/bin/sh
# Execute the multiprocessor scheduling probe on QEMU: kernel threads that
# never yield run under the scheduler on four CPUs, placed at wake-up,
# pulled by idle CPUs and moved by periodic balancing, each CPU preempted
# only by the one-shot timer programmed for it and by the reschedule
# interrupt (Tarwin sections 12 and 17.2).
#
# QEMU's emulated CPUs have no TSC-deadline timer, so the run needs hardware
# virtualization; without it nothing is executed and the script exits 77.
# `cpu-pm` lets KVM pass MONITOR/MWAIT through on a host that has it; where
# it does not, the probe's exact idle evidence falls back to the HLT path.
# Time is then the host's, not counted in instructions as in the aarch64 and
# rv64 runs, and the four CPUs are four host threads the host may take off
# its processors. The probe prints how long that was (`host.stolen.ns`).
# Set TARWIN_PROBE_OUT to keep the image and the log.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ ! -w /dev/kvm ]; then
  echo "x64 multiprocessor scheduling probe: no KVM, not executed" >&2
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
    -accel kvm -cpu "$1" -overcommit cpu-pm=on -smp 4 -m 256 -display none -nodefaults \
    -monitor none -no-reboot -machine q35 \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/uart" \
    -kernel "$out/smp-scheduling-probe.elf" \
    >"$out/qemu.log" 2>&1 || status=$?
}

# A CPU without the crystal ratio of CPUID leaf 15H reports no rate through
# KVM unless the machine is given one. The host's own rate keeps the guest
# counter unscaled, and a wrong one cannot pass, because the probe holds the
# rate to the power-management timer.
#
# The tightest bound the scenario checks is one millisecond. A run that
# fails although the host took less than that from the four CPUs together
# is a failure at once: nothing the host did can account for it. A run that
# fails after the host took more says nothing about the scheduler, because
# a CPU that was off the processor for a millisecond puts a figure out of
# its bound without the scheduler having done anything, so it is run again,
# a bounded number of times. When every one of them was disturbed, the
# probe was not executed: the script says so and exits 77. A run passes
# only by holding every bound in the host's own time, disturbed or not.
stolen() { sed -n 's/^host\.stolen\.ns=//p' "$out/uart" | tail -n 1; }
cpu=host,tsc-deadline=on,x2apic=on
rated=no
attempt=1
disturbed=no
while :; do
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
  taken=$(stolen)
  disturbed=no
  [ "${taken:-0}" -ge 1000000 ] || break
  disturbed=yes
  [ "$attempt" -lt 10 ] || break
  echo "x64 multiprocessor scheduling probe: attempt $attempt: $(tail -n 1 "$out/uart") after the host took $taken ns from the CPUs" >&2
  attempt=$((attempt + 1))
done
cat "$out/qemu.log"
if grep -Fx 'FAIL ao' "$out/uart" >/dev/null; then
  echo "x64 multiprocessor scheduling probe: the host reports no stolen time, not executed" >&2
  exit 77
fi
cat "$out/uart"
if [ "$status" -ne 33 ] && [ "$disturbed" = yes ]; then
  echo "x64 multiprocessor scheduling probe: the host took its CPUs away in every one of $attempt runs, not executed" >&2
  exit 77
fi
if [ "$status" -ne 33 ]; then
  echo "qemu multiprocessor scheduling probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-SMP-SCHEDULING' "$out/uart" >/dev/null

if grep -Fx 'idle.x64.composition.state=1' "$out/uart" >/dev/null; then
  echo "x64 multiprocessor scheduling: threads ran under the scheduler on four CPUs with composed MONITOR/MWAIT idle"
else
  echo "x64 multiprocessor scheduling: threads ran under the scheduler on four CPUs with interrupt-only idle"
fi
