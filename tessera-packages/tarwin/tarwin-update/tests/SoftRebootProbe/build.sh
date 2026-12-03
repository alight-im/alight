#!/bin/sh
# Build the soft-reboot probe for one ISA into the directory given: the new
# kernel, the boot set that carries it, and the old kernel that holds the
# boot set as its slot B. Kernel code is compiled as kernel code is
# (Embedded Swift, no allocation, general-purpose registers only).
#   build.sh <aarch64|x64|rv64> <output directory>
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$package/.." && pwd)
isa=$1
out=$2

case $isa in
  aarch64)
    triple=aarch64-none-none-elf; ctarget=aarch64-none-elf; cflags=
    xcc="-Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard"
    old=0x40080000; new=0x46000000 ;;
  x64)
    triple=x86_64-unknown-none-elf; ctarget=x86_64-unknown-elf; cflags=-ffreestanding
    xcc="-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xcc -fcf-protection=full"
    old=0x100000; new=0x6000000 ;;
  rv64)
    triple=riscv64-none-none-eabi; ctarget=riscv64-unknown-elf
    cflags="-march=rv64imac_zicsr -mabi=lp64 -mno-relax"
    xcc="-Xcc -march=rv64imac_zicsr -Xcc -mabi=lp64 -Xcc -mcmodel=medany -Xcc -mno-relax"
    old=0x80200000; new=0x86000000 ;;
  *) echo "build.sh: unknown ISA $isa" >&2; exit 2 ;;
esac
for tool in clang ld.lld llvm-objcopy swiftc sha256sum; do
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
object TarwinUpdate -emit-module -emit-module-path "$out/TarwinUpdate.swiftmodule" \
  "$package"/Sources/TarwinUpdate/*.swift
object ProbeNew "$here/Common.swift" "$here/Arch.swift" "$here/New.swift"
object ProbeOld "$here/Common.swift" "$here/Arch.swift" "$here/Old.swift"

# shellcheck disable=SC2086
clang --target="$ctarget" $cflags -c "$package/trampoline/$isa.S" -o "$out/trampoline.o"
# shellcheck disable=SC2086
clang --target="$ctarget" $cflags -c "$here/$isa/Boot.S" -o "$out/BootNew.o"
ld.lld --gc-sections -T "$here/layout.ld" --defsym=PROBE_BASE="$new" \
  "$out/BootNew.o" "$out/ProbeNew.o" "$out/TarwinUpdate.o" "$out/TarwinBoot.o" "$out/KCore.o" \
  -o "$out/new.elf"
llvm-objcopy -O binary "$out/new.elf" "$out/new.bin"

# The boot set: header, then the kernel image.
cat >"$out/bootset.S" <<'BOOTSET'
.section .bootset,"a"
start:
    .long 0x53425054              /* "TPBS" */
    .long 0                       /* entry offset in the kernel image */
    .quad 7                       /* security version */
    .quad kernel - start
    .quad kernel_end - kernel
    .ascii "system image root of this train."
kernel:
    .incbin "new.bin"
kernel_end:
BOOTSET
# shellcheck disable=SC2086
(cd "$out" && clang --target="$ctarget" $cflags -c bootset.S -o bootset.o)
llvm-objcopy -O binary -j .bootset "$out/bootset.o" "$out/bootset.bin"
sha256sum "$out/bootset.bin" | cut -d' ' -f1 | sed 's/../0x&,/g; s/^/.byte /; s/,$//' \
  >"$out/bootset-digest.inc"

# shellcheck disable=SC2086
(cd "$out" && clang --target="$ctarget" $cflags -DPROBE_OLD -I "$out" -c "$here/$isa/Boot.S" -o BootOld.o)
ld.lld --gc-sections -T "$here/layout.ld" --defsym=PROBE_BASE="$old" \
  "$out/BootOld.o" "$out/ProbeOld.o" "$out/TarwinUpdate.o" "$out/TarwinBoot.o" "$out/KCore.o" \
  "$out/trampoline.o" -o "$out/soft-reboot-probe.elf"
