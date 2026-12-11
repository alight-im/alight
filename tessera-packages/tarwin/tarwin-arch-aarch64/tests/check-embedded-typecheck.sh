#!/bin/sh
# Type-check the exact Embedded/aarch64 conditional compilation paths. The
# ordinary host test build intentionally compiles the hardware-neutral model
# code only, so without this gate a syntax or type error in EL2 entry glue can
# remain invisible until the kernel composition build.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
. "$here/compile-queue.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

features="-enable-experimental-feature Embedded -enable-experimental-feature Extern -enable-experimental-feature RawLayout"
target="-target aarch64-none-none-elf"

# A whole-module Embedded typecheck is intentionally one compiler invocation
# for each module; it is a fast syntax/type boundary check, not a parallel
# release build.
# shellcheck disable=SC2086
aarch64_swiftq_compile swiftc -wmo $target $features -enable-builtin-module \
  -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  -typecheck "$kcore"/Sources/KCore/*.swift -module-name KCore

# shellcheck disable=SC2086
aarch64_swiftq_compile swiftc -wmo $target $features -enable-builtin-module -I "$out" \
  -typecheck "$root"/Sources/TarwinArchAarch64/*.swift -module-name TarwinArchAarch64

echo "aarch64 embedded Swift conditional paths: typechecked"
