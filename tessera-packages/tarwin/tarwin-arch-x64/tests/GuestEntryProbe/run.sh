#!/bin/sh
# Execute the real x64 guest-entry routines on a processor that has the
# extension: SVM on QEMU's emulated AMD CPU, and VMX through KVM when this
# machine is an Intel host that offers nested virtualization. The VMX run
# enters and leaves root operation through the same VMXON/VMXOFF objects the
# architecture exposes to the kernel.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld --gc-sections -T "$here/probe.ld" "$out/Boot.o" "$out/Entry.o" -o "$out/probe.elf"

# run <name> <expected line> <qemu arguments>...
run() {
  name=$1
  expected=$2
  shift 2
  set +e
  timeout 60s qemu-system-x86_64 -smp 1 -m 128 -display none -nodefaults -monitor none \
    -no-reboot -machine q35 -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -serial "file:$out/$name.uart" -kernel "$out/probe.elf" "$@" >"$out/$name.log" 2>&1
  status=$?
  set -e
  cat "$out/$name.uart" 2>/dev/null || :
  if [ "$status" -ne 33 ] || ! grep -Fxq "$expected" "$out/$name.uart"; then
    cat "$out/$name.log" >&2
    echo "x64 guest entry ($name): qemu exited with status $status" >&2
    exit 1
  fi
}

# -icount makes the time-stamp counter count instructions, which is what the
# probe's cost bound is stated in.
run svm X64-GUEST-ENTRY-SVM -accel tcg -cpu max,vendor=AuthenticAMD,svm=on -icount shift=0
echo "x64 guest entry: SVM run, exit, register exchange and host state passed"

nested=/sys/module/kvm_intel/parameters/nested
if [ -r /dev/kvm ] && [ -w /dev/kvm ] && [ -r "$nested" ] \
  && grep -Eq '^(Y|1)$' "$nested"; then
  run vmx X64-GUEST-ENTRY-VMX -accel kvm -cpu host
  echo "x64 guest entry: VMX launch, resume, exit, register exchange and failed entries passed"
else
  echo "x64 guest entry: VMX not executed (needs an Intel host with nested virtualization through KVM)"
fi
