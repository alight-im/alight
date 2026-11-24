#!/bin/sh
# Compile TarwinGPUDonation and the kernel modules it joins as freestanding
# Embedded Swift with heap allocation disabled, for every Tarwin target, and
# then a probe that uses every entry with a concrete scheduler, so the
# specialized code is checked too. A change that type-checks on the host but
# cannot enter the kernel image fails here. It does not link or boot a kernel.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    nice -n 10 "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module TarwinTime "$root/tarwin-time/Sources/TarwinTime"
    compile_module TarwinSync "$root/tarwin-sync/Sources/TarwinSync"
    compile_module TarwinSched "$root/tarwin-sched/Sources/TarwinSched"
    compile_module TarwinWaitDonation "$root/tarwin-syscall/wait-donation/Sources/TarwinWaitDonation"
    compile_module TarwinGPUDonation "$here/Sources/TarwinGPUDonation"
    compile_module TarwinGPUDonationProbe "$here/Embedded"
    echo "Compiled TarwinGPUDonation: $target"
done
