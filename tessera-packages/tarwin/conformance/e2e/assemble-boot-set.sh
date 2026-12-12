#!/bin/bash
# Assemble the signed W0 boot set for one architecture from the tree's own
# producers:
#
#   assemble-boot-set.sh <aarch64|x64> <output directory> [<tool build directory>]
#
# 1. the W0 kernel object (`tessera/build/tarwin-stage0/kernel-object.sh`),
# 2. the Tarwin kernel image (`Stage0Image`),
# 3. its native signature under a fresh disposable QEMU-only identity
#    (`tarwin-loader`'s `sign-fixture`), checked again on the host,
# 4. the boot-set archive holding the signed kernel (`Stage0Image bootset`),
# 5. the archive's detached signature, checked again on the host.
#
# Leaves `BOOT.TIR`, `BOOT.SIG` and the identity's public enrollment
# `enrollment.pub` in the output directory; the private identity is deleted.
# There is no rv64 kernel image producer in the tree, so rv64 is refused.
#
# Needs the toolchain of `toolchain.sh` and an OpenSSL with ML-DSA (3.5 or
# later) as `openssl` on PATH or named by `OPENSSL`.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
packages=$(CDPATH= cd -- "$here/../../.." && pwd)
stage0=$packages/tessera/build/tarwin-stage0
loader=$packages/tarwin/tarwin-loader
usage="usage: assemble-boot-set.sh <aarch64|x64> <output directory> [<tool build directory>]"
arch=${1:?$usage}
output=${2:?$usage}
tools=${3:-$output/tools}
case "$arch" in
    aarch64) object_arch=aarch64;;
    x64) object_arch=x86_64;;
    *) echo "assemble-boot-set.sh: no kernel image producer for $arch" >&2; exit 3;;
esac
. "$here/toolchain.sh"

mkdir -p "$output" "$tools"
umask 077
identity=$output/identity
rm -rf "$identity"
trap 'rm -rf "$identity"' EXIT

product() {  # <package directory> <product> -> path of the built executable
    tarwin_conformance_compile swift build -j 2 --package-path "$1" --scratch-path "$tools/$2" --product "$2" >&2
    echo "$(tarwin_conformance_compile swift build -j 2 --package-path "$1" --scratch-path "$tools/$2" --show-bin-path)/$2"
}
image_tool=$(product "$stage0" Stage0Image)
signer=$(product "$loader" sign-fixture)

runharness env EMBEDDED_SWIFTC="$swiftc" bash "$stage0/kernel-object.sh" "$output/kernel.o" "$object_arch" >&2
"$image_tool" "$output/kernel.o" "$output/kernel.unsigned.elf" >&2

# The train and TIR version the W0 fixture is defined for (SIGN-FIXTURE.md).
train=26.11.1
tir=26.11.2
rm -f "$output/kernel.elf" "$output/BOOT.TIR" "$output/BOOT.SIG" "$output/enrollment.pub"
"$signer" init "$identity" >&2
"$signer" enroll "$identity" "$output/enrollment.pub" >&2
"$signer" sign-image "$identity" "$arch" "$train" "$tir" "$output/kernel.unsigned.elf" "$output/kernel.elf" >&2
"$signer" verify-image "$identity" "$arch" "$train" "$tir" "$output/kernel.elf" >&2
"$image_tool" bootset "$output/kernel.elf" "$output/BOOT.TIR" >&2
"$signer" sign-set "$identity" "$output/BOOT.TIR" "$output/BOOT.SIG" >&2
"$signer" verify-set "$identity" "$output/BOOT.TIR" "$output/BOOT.SIG" >&2
echo "$output"
