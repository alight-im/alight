#!/bin/sh
# Run a soft reboot (Tarwin section 29.3) on QEMU's reference machine for
# each ISA given (default: all three). The old kernel performs the package's
# soft reboot into the kernel of the boot set in its slot B; the new kernel
# checks the state it was entered in with TarwinBoot's readers and reports
# how long the handover took.
#   run.sh [aarch64] [x64] [rv64]
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -gt 0 ] || set -- aarch64 x64 rv64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

for isa in "$@"; do
  out="$work/$isa"
  sh "$here/build.sh" "$isa" "$out" "$work/swiftpm"
  common="-accel tcg -smp 2 -m 256 -display none -nodefaults -monitor none -no-reboot"
  pass=0
  case $isa in
    aarch64)
      set -- qemu-system-aarch64 -machine virt,gic-version=3,secure=off,virtualization=on \
        -cpu max -semihosting-config enable=on,target=native ;;
    x64)
      set -- qemu-system-x86_64 -machine q35 -cpu max \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04
      pass=33 ;;
    rv64)
      # Tarwin's rv64 supervisor profile includes the hypervisor extension,
      # environment-control CSR and control-flow mechanisms the trampoline
      # neutralises. `max` is the reference machine's complete implementation.
      # icount makes instret exact, so the entered kernel can prove the
      # memory-free predictor overwrite loops retired their bounded branch
      # history and return-stack iterations rather than merely existing in
      # the copied instruction stream. The APLIC/IMSIC topology is explicit
      # because indirect IMSIC file state is unconditional trampoline-owned
      # evidence in the admitted machine profile.
      set -- qemu-system-riscv64 -machine virt,aia=aplic-imsic -cpu max -icount shift=0 ;;
  esac
  set +e
  # shellcheck disable=SC2086
  nice -n 10 timeout 120s "$@" $common -serial "file:$out/console" \
    -kernel "$out/soft-reboot-probe.elf" >"$out/qemu.log" 2>&1
  status=$?
  set -e
  cat "$out/qemu.log"
  grep -a 'SOFT-REBOOT-PROBE' "$out/console" 2>/dev/null || :
  if [ "$status" -ne "$pass" ]; then
    echo "soft-reboot probe ($isa): qemu exited with status $status" >&2
    exit 1
  fi
  # Firmware consoles end lines with a carriage return as well.
  tr -d '\r' <"$out/console" >"$out/lines"
  for line in 'SOFT-REBOOT-PROBE damaged boot set refused' \
    'SOFT-REBOOT-PROBE unenrolled signer and rolled-back boot set refused' \
    'SOFT-REBOOT-PROBE kernel image these processors cannot run refused' \
    'SOFT-REBOOT-PROBE parked processor released' \
    'SOFT-REBOOT-PROBE PASS'; do
    grep -Fx "$line" "$out/lines" >/dev/null || {
      echo "soft-reboot probe ($isa): missing \"$line\"" >&2
      exit 1
    }
  done
  echo "soft reboot ($isa): old kernel verified, measured and entered the new kernel"
done
