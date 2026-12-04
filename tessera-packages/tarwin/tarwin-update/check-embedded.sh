#!/bin/sh
# Compile tarwin-update's kernel modules as the kernel compiles: Embedded
# Swift, no allocation, for the three reference ISAs. This does not link a
# kernel; tests/SoftRebootProbe does that and runs one. Every module is
# attempted so one dependency's failure shows the whole cascade.
#   check-embedded.sh [aarch64] [x64] [rv64]
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$here
tarwin=$(CDPATH= cd -- "$package/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

compiler=${SWIFTC:-}
if [ -n "$compiler" ]; then
  case $compiler in
    */*) [ -x "$compiler" ] || compiler= ;;
    *) compiler=$(command -v -- "$compiler" 2>/dev/null || true) ;;
  esac
else
  compiler=$(command -v swiftc 2>/dev/null || true)
fi
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
if [ -z "$compiler" ]; then
  echo "swiftc is required for the freestanding compile gate" >&2
  exit 2
fi

[ $# -gt 0 ] || set -- aarch64 x64 rv64

# The generated sources every build of TarwinUpdate compiles: the digest of
# the system-call table and the train window of TARWIN-CHANGES.md.
if ! "$nicecmd" -n 10 swift run -j 2 --package-path "$package" \
  --scratch-path "$out/swiftpm" tarwin-call-table-digest \
  "$tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift" \
  "$out/RunningCallTable.swift" >"$out/table.log" 2>&1; then
  cat "$out/table.log" >&2
  exit 1
fi
if ! "$nicecmd" -n 10 swift run -j 2 --package-path "$package" \
  --scratch-path "$out/swiftpm" tarwin-train-window \
  "$tarwin/TARWIN-CHANGES.md" "$out/RunningTrainWindow.swift" \
  >"$out/window.log" 2>&1; then
  cat "$out/window.log" >&2
  exit 1
fi

failures=
for isa in "$@"; do
  case $isa in
    aarch64)
      triple=aarch64-none-none-elf
      xcc="-Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard" ;;
    x64)
      triple=x86_64-unknown-none-elf
      xcc="-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xcc -fcf-protection=full" ;;
    rv64)
      triple=riscv64-none-none-eabi
      xcc="-Xcc -march=rv64imac_zicsr -Xcc -mabi=lp64 -Xcc -mcmodel=medany -Xcc -mno-relax" ;;
    *) echo "check-embedded.sh: unknown ISA $isa" >&2; exit 2 ;;
  esac
  dir="$out/$isa"
  mkdir "$dir"
  targetfailures=

  compile_module() {
    module=$1
    shift
    echo "COMPILE $isa:$module"
    # shellcheck disable=SC2086
    "$nicecmd" -n 10 "$compiler" -wmo -parse-as-library -target "$triple" \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -Osize -no-allocations $xcc \
      -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
      -I "$dir" -module-name "$module" -emit-module \
      -emit-module-path "$dir/$module.swiftmodule" "$@" -c -o "$dir/$module.o"
  }

  one() {
    module=$1
    path=$2
    if compile_module "$module" "$tarwin/$path"/*.swift; then
      :
    else
      failures="$failures $isa:$module"
      targetfailures="$targetfailures $module"
    fi
  }

  # Dependency order: only the modules tarwin-update's kernel integration
  # imports. Tarboot is explicit because its sources are in subdirectories.
  one TarwinABI tarwin-syscall/Sources/TarwinABI
  one TarwinSyscall tarwin-syscall/Sources/TarwinSyscall
  one KCore kcore/Sources/KCore
  one TarwinBoot tarwin-boot/Sources/TarwinBoot
  one TarwinSecurity tarwin-security/Sources/TarwinSecurity
  pe=
  [ "$isa" != x64 ] || pe="-D TARBOOT_EFI_PE_COFF"
  # shellcheck disable=SC2086
  if compile_module Tarboot $pe \
    "$tarwin"/tarboot/Sources/Tarboot/*.swift \
    "$tarwin"/tarboot/Sources/Tarboot/BootLoader/*.swift \
    "$tarwin"/tarboot/Sources/Tarboot/Signing/*.swift; then
    :
  else
    failures="$failures $isa:Tarboot"
    targetfailures="$targetfailures Tarboot"
  fi
  one TarwinObject tarwin-object/Sources/TarwinObject
  one TarwinIPC tarwin-ipc/Sources/TarwinIPC
  one TarwinIoCompletion tarwin-device/Sources/TarwinIoCompletion
  one TarwinMM tarwin-mm/Sources/TarwinMM
  one TarwinTime tarwin-time/Sources/TarwinTime
  one TarwinSched tarwin-sched/Sources/TarwinSched
  one TarwinPower tarwin-power/Sources/TarwinPower
  one TarwinDevice tarwin-device/Sources/TarwinDevice
  one TarwinPowerDevices tarwin-power/Sources/TarwinPowerDevices
  one TarwinTaskCore tarwin-task/Sources/TarwinTaskCore
  one TarwinFsWire trfs/Sources/TarwinFsWire
  one TRFS trfs/Sources/TRFS

  # tarwin-update itself. The digest and version modules are separate so the
  # build tools can use them before TarwinUpdate's generated sources exist.
  if compile_module TarwinUpdateDigest -package-name tarwin_update \
    "$package"/Sources/TarwinUpdateDigest/*.swift; then
    :
  else
    failures="$failures $isa:TarwinUpdateDigest"
    targetfailures="$targetfailures TarwinUpdateDigest"
  fi
  if compile_module TarwinUpdateVersion -package-name tarwin_update \
    "$package"/Sources/TarwinUpdateVersion/*.swift; then
    :
  else
    failures="$failures $isa:TarwinUpdateVersion"
    targetfailures="$targetfailures TarwinUpdateVersion"
  fi
  if compile_module TarwinUpdate -package-name tarwin_update \
    "$package"/Sources/TarwinUpdate/*.swift \
    "$out/RunningCallTable.swift" "$out/RunningTrainWindow.swift"; then
    :
  else
    failures="$failures $isa:TarwinUpdate"
    targetfailures="$targetfailures TarwinUpdate"
  fi
  one TarwinUpdateAuthority tarwin-update/Sources/TarwinUpdateAuthority
  one TarwinUpdateDevices tarwin-update/Sources/TarwinUpdateDevices
  one TarwinUpdateProcesses tarwin-update/Sources/TarwinUpdateProcesses
  one TarwinUpdateLive tarwin-update/Sources/TarwinUpdateLive

  if [ -z "$targetfailures" ]; then
    echo "Compiled update kernel modules: $isa"
  fi
done

if [ -n "$failures" ]; then
  echo "update freestanding compile FAILED for:$failures" >&2
  exit 1
fi
