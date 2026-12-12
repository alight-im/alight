#!/bin/sh
set -eu
support=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
hv=$(cd "$support/../.." && pwd)
if [ -n "${SWIFT_TOOLCHAIN:-}" ]; then
  tc=$SWIFT_TOOLCHAIN
else
  swiftc_path=$(command -v swiftc) || {
    echo 'swiftc is not on PATH; set SWIFT_TOOLCHAIN to a toolchain bin directory' >&2
    exit 2
  }
  tc=$(CDPATH= cd -- "$(dirname -- "$swiftc_path")" && pwd)
fi
for tool in swift swiftc clang ld.lld; do
  if [ ! -x "$tc/$tool" ]; then
    echo "$tc/$tool is not executable; set SWIFT_TOOLCHAIN to a complete toolchain bin directory" >&2
    exit 2
  fi
done
out=$(mktemp -d)
pid=
trap 'if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi; rm -rf "$out"' EXIT
trap 'exit 1' INT TERM
isa=$1
profile=${2:-probe}
case "$isa:$profile" in arm:irq|rv64:irq|arm:kernel|rv64:kernel|x64:kernel|arm:metal|rv64:metal|x64:metal|arm:storage|rv64:storage|x64:storage|*:probe) ;; *) exit 2;; esac
rvMachine=virt
# QEMU exposed the pre-ratification hypervisor extension as x-h through 6.x
# and the ratified extension as h from 7.0. Select the host emulator's spelling;
# RV64_QEMU_CPU remains an explicit override for downstream or future QEMU builds.
rvCpu=${RV64_QEMU_CPU:-}
qemuVersion=$(qemu-system-riscv64 --version 2>/dev/null | sed -n 's/.*version \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')
qemuMajor=${qemuVersion%% *}
qemuMinor=${qemuVersion#* }
if [ "$qemuMinor" = "$qemuVersion" ]; then qemuMinor=0; fi
if [ -z "$rvCpu" ]; then
  if [ -n "$qemuMajor" ] && [ "$qemuMajor" -lt 7 ]; then
    rvCpu='rv64,x-h=true'
  else
    rvCpu='rv64,h=true'
  fi
fi
# QEMU's TCG model first implements Zcb in 8.1. Include that exact MMIO
# coverage on emulators that can execute it while preserving the older H
# probe elsewhere; RV64_PROBE_ZCB overrides the version-derived choice.
rvProbeZcb=${RV64_PROBE_ZCB:-}
if [ -z "$rvProbeZcb" ]; then
  rvProbeZcb=0
  if [ -z "${RV64_QEMU_CPU:-}" ] && [ -n "$qemuMajor" ]; then
    if [ "$qemuMajor" -gt 8 ] || { [ "$qemuMajor" -eq 8 ] && [ "$qemuMinor" -ge 1 ]; }; then
      rvProbeZcb=1
    fi
  fi
fi
if [ "$rvProbeZcb" = 1 ]; then
  case ",$rvCpu," in
    *,zcb=true,*) ;;
    *) rvCpu="$rvCpu,zcb=true" ;;
  esac
fi
case "$isa" in
  arm)
    here="$hv/tests/ArmStageTwoProbe"
    arch=aarch64-none-none-elf
    march=armv8.2-a
    pass='TARWIN EL2 STAGE2 PASS'
    set -- -Xcc -mgeneral-regs-only -Xcc -mstrict-align
    ;;
  rv64)
    here="$hv/tests/RVStageTwoProbe"
    arch=riscv64-none-none-eabi
    march=rv64imah_zicsr_zifencei
    pass='TARWIN RV64 GSTAGE PASS'
    set -- -Xcc -mcmodel=medany
    ;;
  x64|vmx-build)
    mode=$1
    here="$hv/tests/X64StageTwoProbe"
    arch=x86_64-unknown-none-elf
    march=x86-64
    pass='TARWIN X64 NPT PASS'
    set -- -Xcc -mno-red-zone -Xcc -mno-sse -Xcc -mno-sse2
    ;;
  *) exit 2 ;;
esac
if [ "$profile" = kernel ] || [ "$profile" = metal ] || [ "$profile" = storage ]; then
  pass="TARWIN DEBUG CONSOLE PASS"
  "$tc/swift" "$here/Image.swift" kernel > "$out/entry.s"
  GUEST_PROFILE="$profile" sh "$hv/tests/DebugGuest/build.sh" "$out" "$arch" "$isa" "$march" "$tc" "$@" >> "$out/entry.s"
elif [ "$profile" = irq ]; then
  pass="TARWIN $isa IRQ TIMER PASS"
  rvMachine="virt,aia=aplic-imsic,aia-guests=1"
  "$tc/swift" "$here/Image.swift" irq > "$out/entry.s"
  "$tc/swift" "$hv/tests/InterruptProbe/$isa.swift" >> "$out/entry.s"
elif [ "${mode:-}" = vmx-build ]; then
  "$tc/swift" "$here/Image.swift" vmx > "$out/entry.s"
  "$tc/swift" "$hv/tests/VMXStageTwoProbe/Instructions.swift" >> "$out/entry.s"
else
  if [ "$isa" = rv64 ] && [ "$rvProbeZcb" = 1 ]; then
    "$tc/swift" "$here/Image.swift" zcb > "$out/entry.s"
  else
    "$tc/swift" "$here/Image.swift" > "$out/entry.s"
  fi
fi
"$tc/clang" -target "$arch" -march="$march" -c "$out/entry.s" -o "$out/entry.o"
set -- "$@" -target "$arch" -wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-builtin-module -Xfrontend -disable-stack-protector -Xfrontend -function-sections
for module in TarwinABI TarwinSyscall; do
  "$tc/swiftc" "$@" -module-name "$module" -I "$out" -emit-module -emit-module-path "$out/$module.swiftmodule" -c "$hv/../tarwin-syscall/Sources/$module/"*.swift -o "$out/$module.o"
done
probe="$here/Probe.swift"
if [ "$profile" = irq ]; then probe="$hv/tests/InterruptProbe/Monitor.swift"; fi
if [ "$profile" = kernel ] || [ "$profile" = metal ] || [ "$profile" = storage ]; then probe="$hv/tests/DebugGuest/Monitor.swift"; fi
if [ "$profile" = metal ]; then set -- "$@" -D METAL_GUEST; fi
if [ "$profile" = storage ]; then set -- "$@" -D STORAGE_GUEST "$hv/../tvmm/Sources/TVMM/ReadOnlyBlockGrant.swift"; fi
if [ "$isa" = rv64 ] && [ "$profile" = probe ] && [ "$rvProbeZcb" = 1 ]; then
  set -- "$@" -D RV64_PROBE_ZCB
fi
if [ "${mode:-}" = vmx-build ]; then probe="$hv/tests/VMXStageTwoProbe/Probe.swift"; fi
set -- "$@" "$hv/Sources/TarwinHV/"*.swift
"$tc/swiftc" "$@" -module-name GuestStageTwoProbe -I "$out" -c "$support/Memory.swift" "$support/SVM.swift" "$support/WriteTracking.swift" "$support/IntegerCheck.swift" "$probe" -o "$out/probe.o"
"$tc/ld.lld" -T "$here/probe.ld" --gc-sections -o "$out/probe.elf" "$out/"*.o
if [ "${mode:-}" = vmx-build ]; then
  if [ -n "${VMX_IMAGE:-}" ]; then cp "$out/probe.elf" "$VMX_IMAGE"; fi
  echo "Linked Intel VMX/EPT diagnostic; execution NOT VERIFIED"
  exit 0
fi
set -- -accel tcg -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot -kernel "$out/probe.elf"
if [ "$profile" = metal ]; then
  : "${METAL_CHECK:?run conformance/check-metal-guest.sh}"
  set -- "$@" -chardev "socket,id=debug,path=$out/uart,server=on,wait=on" -serial chardev:debug
else
  set -- "$@" -serial "file:$out/uart"
fi
case "$arch" in
  aarch64*) qemu-system-aarch64 "$@" -machine virt,virtualization=on,gic-version=3 -cpu max > "$out/qemu.log" 2>&1 & ;;
  riscv64*) qemu-system-riscv64 "$@" -machine "$rvMachine" -cpu "$rvCpu" > "$out/qemu.log" 2>&1 & ;;
  x86_64*) qemu-system-x86_64 "$@" -machine q35 -cpu max,vendor=AuthenticAMD,svm=on,npt=on > "$out/qemu.log" 2>&1 & ;;
esac
pid=$!
if [ "$profile" = metal ]; then
  python3 "$hv/../conformance/metal-integration/connect.py" "$out/uart" "$METAL_CHECK" > "$out/report" 2>&1 || {
    cat "$out/report" "$out/qemu.log" >&2; exit 1;
  }
  cat "$out/report"
  if [ -n "${CAPTURE_DIR:-}" ]; then mkdir -p "$CAPTURE_DIR"; cp "$out/report" "$CAPTURE_DIR/$isa-metal.log"; fi
  exit 0
fi
for i in $(seq 1 100); do
  if grep -Fqx "$pass" "$out/uart" 2>/dev/null; then
    if [ "$profile" = kernel ] || [ "$profile" = storage ]; then
      printf '%s\n' 'TARWIN DEBUG GUEST' 'MEMORY ONLINE' 'BOOT CPU ONLINE' > "$out/expected"
      if [ "$profile" = storage ]; then
        case "${STORAGE_FAULT:-none}" in
          none) echo 'TRFS PAGE VERIFIED' >> "$out/expected" ;;
          payload) echo 'TRFS PAGE REJECTED' >> "$out/expected" ;;
          *) exit 2 ;;
        esac
      fi
      printf '%s\n' "$pass" >> "$out/expected"
      tail -n "$(awk 'END {print NR}' "$out/expected")" "$out/uart" > "$out/result"
      diff -u "$out/expected" "$out/result"
      cat "$out/result"
    else echo "$pass"; fi
    if [ -n "${CAPTURE_DIR:-}" ]; then
      mkdir -p "$CAPTURE_DIR"
      name="$isa-$profile"
      if [ "$profile" = storage ] && [ "${STORAGE_FAULT:-none}" = payload ]; then name="$name-payload-fault"; fi
      cp "$out/uart" "$CAPTURE_DIR/$name.uart"
    fi
    exit 0
  fi
  if grep -q 'TARWIN .* FAIL' "$out/uart" 2>/dev/null || ! kill -0 "$pid" 2>/dev/null; then break; fi
  sleep 0.1
done
cat "$out/qemu.log" "$out/uart" >&2
exit 1
