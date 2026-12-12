#!/bin/sh
# Build the soft-reboot probe for one ISA into the directory given: the new
# kernel, a position-independent link the kernel's linker turns into a
# signed kernel image; the boot set that carries it; and the old kernel that
# holds the boot set as its slot B. Kernel Swift code is compiled as kernel
# code is (Embedded Swift, no allocation, general-purpose registers only);
# architecture assembly probes the lane-state boundary explicitly.
#   build.sh <aarch64|x64|rv64> <output directory> [SwiftPM scratch]
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$package/.." && pwd)
isa=$1
out=$2
scratch=${3:-$out/swiftpm}

case $isa in
  aarch64)
    triple=aarch64-none-none-elf; ctarget=aarch64-none-elf; cflags=
    xcc="-Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard"
    old=0x40080000 ;;
  x64)
    triple=x86_64-unknown-none-elf; ctarget=x86_64-unknown-elf; cflags=-ffreestanding
    xcc="-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xcc -fcf-protection=full"
    old=0x100000 ;;
  rv64)
    triple=riscv64-none-none-eabi; ctarget=riscv64-unknown-elf
    cflags="-march=rv64imafdcv_zicsr -mabi=lp64 -mno-relax"
    xcc="-Xcc -march=rv64imach_zicsr -Xcc -mabi=lp64 -Xcc -mcmodel=medany -Xcc -mno-relax"
    old=0x80200000 ;;
  *) echo "build.sh: unknown ISA $isa" >&2; exit 2 ;;
esac
for tool in clang ld.lld swiftc swift; do
  command -v "$tool" >/dev/null || { echo "build.sh: $tool not on PATH" >&2; exit 2; }
done
mkdir -p "$out"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  # shellcheck disable=SC2086
  nice -n 10 swiftc -wmo -parse-as-library -target "$triple" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -Osize -no-allocations $xcc \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -I "$out" -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$tarwin"/kcore/Sources/KCore/*.swift
object TarwinBoot -emit-module -emit-module-path "$out/TarwinBoot.swiftmodule" \
  "$tarwin"/tarwin-boot/Sources/TarwinBoot/*.swift
object TarwinSecurity -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
  "$tarwin"/tarwin-security/Sources/TarwinSecurity/*.swift
# x64 firmware calls use the PE/COFF convention, as in tarboot's own build.
pe=
[ "$isa" != x64 ] || pe="-D TARBOOT_EFI_PE_COFF"
# shellcheck disable=SC2086
object Tarboot $pe -emit-module -emit-module-path "$out/Tarboot.swiftmodule" \
  "$tarwin"/tarboot/Sources/Tarboot/*.swift "$tarwin"/tarboot/Sources/Tarboot/*/*.swift
object TarwinUpdateDigest -package-name tarwin_update -emit-module \
  -emit-module-path "$out/TarwinUpdateDigest.swiftmodule" \
  "$package"/Sources/TarwinUpdateDigest/*.swift
# The digest of the system-call table, stated as the package's build states it.
nice -n 10 swift run -j 2 --package-path "$package" \
  --scratch-path "$scratch" tarwin-call-table-digest \
  "$tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift" "$out/RunningCallTable.swift" \
  >"$out/table.log" 2>&1 || { cat "$out/table.log" >&2; exit 1; }
object TarwinUpdateVersion -package-name tarwin_update -emit-module \
  -emit-module-path "$out/TarwinUpdateVersion.swiftmodule" \
  "$package"/Sources/TarwinUpdateVersion/*.swift
# The train and its window, stated as the package's build states them.
nice -n 10 swift run -j 2 --package-path "$package" \
  --scratch-path "$scratch" tarwin-train-window \
  "$tarwin/TARWIN-CHANGES.md" "$out/RunningTrainWindow.swift" \
  >"$out/window.log" 2>&1 || { cat "$out/window.log" >&2; exit 1; }
object TarwinUpdate -package-name tarwin_update -emit-module \
  -emit-module-path "$out/TarwinUpdate.swiftmodule" \
  "$package"/Sources/TarwinUpdate/*.swift "$out/RunningCallTable.swift" "$out/RunningTrainWindow.swift"
object TarwinUpdateAuthority -emit-module \
  -emit-module-path "$out/TarwinUpdateAuthority.swiftmodule" \
  "$package"/Sources/TarwinUpdateAuthority/*.swift
object ProbeNew "$here/Common.swift" "$here/Arch.swift" "$here/New.swift"
object ProbeOld "$here/Common.swift" "$here/Arch.swift" "$here/Old.swift"

kernel="$out/TarwinUpdateAuthority.o $out/TarwinUpdate.o $out/TarwinUpdateVersion.o $out/TarwinUpdateDigest.o $out/Tarboot.o $out/TarwinSecurity.o \
$out/TarwinBoot.o $out/KCore.o"

# shellcheck disable=SC2086
clang --target="$ctarget" $cflags -c "$package/trampoline/$isa.S" -o "$out/trampoline.o"
# shellcheck disable=SC2086
clang --target="$ctarget" $cflags -c "$here/$isa/Boot.S" -o "$out/BootNew.o"
ld.lld --gc-sections -pie -z norelro -z max-page-size=16384 --no-dynamic-linker \
  -T "$here/kernel.ld" "$out/BootNew.o" "$out/ProbeNew.o" $kernel -o "$out/new.pie"

# The train: the kernel image in slot B's signed boot set, the signed
# manifest and the installation's trust state, each between two addresses of
# a table.
nice -n 10 swift run -j 2 --package-path "$package" \
  --scratch-path "$scratch" tarwin-probe-train "$out/new.pie" "$out" \
  >"$out/train.log" 2>&1 || { cat "$out/train.log" >&2; exit 1; }
{
  n=0
  for file in boot-b.tir boot-b.sig train.ttrn train.sig root.der stranger.der revoked.trv \
    instant.bin; do
    printf '.balign 4096\nprobe_train_%s:\n    .incbin "%s"\nprobe_train_%s_end:\n' "$n" "$file" "$n"
    n=$((n + 1))
  done
  printf '.balign 8\nprobe_train_table:\n'
  i=0
  while [ "$i" -lt "$n" ]; do
    printf '    .quad probe_train_%s, probe_train_%s_end\n' "$i" "$i"
    i=$((i + 1))
  done
} >"$out/train.inc"

# shellcheck disable=SC2086
(cd "$out" && clang --target="$ctarget" $cflags -DPROBE_OLD -I "$out" -c "$here/$isa/Boot.S" -o BootOld.o)
ld.lld --gc-sections -T "$here/layout.ld" --defsym=PROBE_BASE="$old" \
  "$out/BootOld.o" "$out/ProbeOld.o" $kernel "$out/trampoline.o" -o "$out/soft-reboot-probe.elf"
