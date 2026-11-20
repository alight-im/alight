#!/bin/sh
# Cross-assemble the aarch64 entry primitives and check their link boundary.
# Host SwiftPM builds compile this file empty because __aarch64__ is false, so
# this is the smallest conformance check that exercises the real assembly.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

defined="$out/defined"
llvm-nm --defined-only "$out/Entry.o" >"$defined"
for symbol in \
  tarwin_aarch64_kernel_entry \
  tarwin_aarch64_context_init \
  tarwin_aarch64_context_switch \
  tarwin_aarch64_install_exception_vectors \
  tarwin_aarch64_eret_frame \
  tarwin_aarch64_vectors \
  tarwin_aarch64_ldtr8 \
  tarwin_aarch64_sttr8 \
  tarwin_aarch64_tlbi \
  tarwin_aarch64_icc_read_iar1 \
  tarwin_aarch64_icc_write_sgi1r; do
  grep -q " $symbol\$" "$defined"
done

undefined="$out/undefined"
llvm-nm -u "$out/Entry.o" | awk '{print $2}' | sort >"$undefined"
cat >"$out/expected-undefined" <<'EOF'
tarwin_aarch64_exception_dispatch
tarwin_kernel_bootstrap
tarwin_kernel_thread_exit
EOF
cmp "$out/expected-undefined" "$undefined"

echo "aarch64 entry assembly: cross-assembled and link boundary checked"
