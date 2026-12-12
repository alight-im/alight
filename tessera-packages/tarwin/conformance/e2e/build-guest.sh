#!/bin/bash
# Build the end-to-end boot guest as the PE32+ image firmware starts from the
# removable-media path, for one architecture:
#
#   build-guest.sh <aarch64|x64|rv64> <work directory>
#
# Compiles tarboot's sources (KCore, TarwinBoot, TarwinSecurity, Tarboot) unmodified as
# Embedded Swift modules and links `guest/` against them. Prints the path of
# the image, `<work directory>/BOOT<arch>.EFI`.
#
# Needs a swift.org toolchain with the Embedded Swift standard library (see
# `toolchain.sh`). rv64 also needs EDK II BaseTools (`EDK_BASETOOLS`),
# because LLVM has no RISC-V PE/COFF target.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../.." && pwd)
arch=${1:?usage: build-guest.sh <aarch64|x64|rv64> <work directory>}
work=${2:?usage: build-guest.sh <aarch64|x64|rv64> <work directory>}
case "$arch" in
    aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc; name=BOOTAA64.EFI; defines=();;
    x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc; name=BOOTX64.EFI; defines=(-D TARBOOT_EFI_PE_COFF);;
    rv64) triple=riscv64-none-none-eabi; pe=; name=BOOTRISCV64.EFI; defines=();;
    *) echo "build-guest.sh: unknown architecture $arch" >&2; exit 2;;
esac

. "$here/toolchain.sh"
for tool in clang ld.lld lld-link; do
    [[ -x $bin/$tool ]] || { echo "build-guest.sh: $bin has no $tool" >&2; exit 2; }
done

mkdir -p "$work"
flags=(-target "$triple" -enable-experimental-feature Embedded -enable-experimental-feature RawLayout
    -enable-experimental-feature Extern -enable-builtin-module -wmo -O
    -Xfrontend -disable-stack-protector -parse-as-library -I "$work" ${defines[@]+"${defines[@]}"})

profile=(-no-allocations)
module() {
    local name=$1; shift
    compile "${flags[@]}" ${profile[@]+"${profile[@]}"} -module-name "$name" -emit-module \
        -emit-module-path "$work/$name.swiftmodule" "$@"
}
module KCore "$tarwin"/kcore/Sources/KCore/*.swift
module TarwinBoot "$tarwin"/tarwin-boot/Sources/TarwinBoot/*.swift
# The one module of tarboot's that allocates (as tarboot's own images build it).
profile=()
module TarwinSecurity "$tarwin"/tarwin-security/Sources/TarwinSecurity/*.swift
# Every source of the library, wherever tarboot keeps it.
profile=(-no-allocations)
sources=()
while IFS= read -r -d '' source; do sources+=("$source"); done \
    < <(find "$tarwin/tarboot/Sources/Tarboot" -name '*.swift' -print0 | sort -z)
module Tarboot "${sources[@]}"

# Embedded Swift modules carry their bodies, so the guest's one LLVM module
# holds everything the image needs; whatever tarboot code the guest does not
# reach is dropped at link time.
compile "${flags[@]}" -no-allocations -module-name BootE2EGuest -emit-ir -o "$work/guest.ll" "$here/guest/Entry.swift"
# The memory routines are their own object outside link-time
# optimization, so no pass rewrites one of them into a call to itself.
compile "${flags[@]}" -no-allocations -module-name BootE2ERuntime -emit-ir -o "$work/runtime.ll" "$here/guest/Runtime.swift"

image=$work/$name
if [[ $arch == rv64 ]]; then
    edk=${EDK_BASETOOLS:?set EDK_BASETOOLS to built EDK II BaseTools for rv64}
    [[ -x $edk/Source/C/bin/GenFw ]] || { echo "build-guest.sh: $edk has no built GenFw" >&2; exit 2; }
    tarwin_conformance_compile "$bin/clang" -target "$triple" -mcmodel=medany -msmall-data-limit=0 -mno-relax -flto -O2 \
        -Wno-override-module -c "$work/guest.ll" -o "$work/guest.o"
    tarwin_conformance_compile "$bin/clang" -target "$triple" -mcmodel=medany -msmall-data-limit=0 -mno-relax -O0 \
        -Wno-override-module -c "$work/runtime.ll" -o "$work/runtime.o"
    tarwin_conformance_compile "$bin/ld.lld" -m elf64lriscv -pie --no-dynamic-linker --emit-relocs --no-relax --gc-sections \
        -e efi_main -T "$edk/Scripts/GccBase.lds" --defsym=PECOFF_HEADER_SIZE=0x240 \
        "$work/guest.o" "$work/runtime.o" -o "$work/guest.elf"
    "$edk/Source/C/bin/GenFw" -e UEFI_APPLICATION -o "$image" "$work/guest.elf"
else
    tarwin_conformance_compile "$bin/clang" -target "$pe" -mno-stack-arg-probe -flto -O2 -Wno-override-module \
        -c "$work/guest.ll" -o "$work/guest.obj"
    tarwin_conformance_compile "$bin/clang" -target "$pe" -mno-stack-arg-probe -O0 -Wno-override-module \
        -c "$work/runtime.ll" -o "$work/runtime.obj"
    tarwin_conformance_compile "$bin/lld-link" /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref \
        "/out:$image" "$work/guest.obj" "$work/runtime.obj"
fi
echo "$image"
