#!/bin/sh
# Compile TarwinObjectRevoke as freestanding Embedded Swift with heap
# allocation disabled for every Tarwin target. This proves the revocation
# machinery can enter the kernel image; it does not link or boot one.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}
queue=${TARWIN_SWIFTQ:-$(command -v swiftq 2>/dev/null || true)}
if [ -z "$queue" ] && [ "${TARWIN_SCRIPT_QUEUE:-}" != yes ] && [ -z "${SWIFTQ_HELD:-}" ]; then
    echo "swiftq is required for TarwinObjectRevoke Embedded Swift compilation" >&2
    exit 2
fi

# The compile is one machine-wide queue admission unless the enclosing gate
# already holds a slot; in that case nested use of the queue can deadlock.
run_swiftc() {
    if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
        nice -n 10 "$compiler" "$@"
    else
        "$queue" run nice -n 10 "$compiler" "$@"
    fi
}

compile_module() {
    module=$1
    path=$2
    run_swiftc \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature Volatile \
        -enable-builtin-module \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o"
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module TarwinObject tarwin-object/Sources/TarwinObject
    compile_module TarwinObjectRevoke tarwin-object/revoke/Sources/TarwinObjectRevoke
    echo "Compiled TarwinObjectRevoke: $target"
done
