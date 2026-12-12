#!/bin/bash
# Assemble a complete, signed section 6.3 boot set around a composed kernel
# image, with the tree's own producers:
#
#   assemble-kernel-boot-set.sh <aarch64|x64|rv64> <kernel image> <output directory> <tool build directory>
#
# 1. the kernel image is signed for the kernel role (`tarwin-image-sign`
#    prepares the message, OpenSSL signs it) under a fresh disposable
#    QEMU-only identity (`tarwin-loader`'s `sign-fixture`),
# 2. the early images are linked (`tarwin-image-link`) and signed the same
#    way, each for its role,
# 3. the set is packed (`tarboot-set`) and its archive signed.
#
# Leaves `BOOT.TIR` and `BOOT.SIG` in the output directory; the private
# identity is deleted.
#
# The tree builds no `tessera.init`, `devicekit.manager`, `LibTessera` or boot
# storage driver as boot-set images yet. Their members are a stand-in image
# (`guest/EarlyImage.S`, linked as tarboot links its own stand-in), which
# tarboot authenticates and measures like any other and nothing runs: a boot of this set cannot get
# past the kernel's own bring-up, which is recorded as its boundary.
#
# Needs the toolchain of `toolchain.sh` and an OpenSSL with ML-DSA (3.5 or
# later) as `openssl` on PATH or named by `OPENSSL`.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../.." && pwd)
usage="usage: assemble-kernel-boot-set.sh <aarch64|x64|rv64> <kernel image> <output directory> <tool build directory>"
arch=${1:?$usage}
kernel=${2:?$usage}
output=${3:?$usage}
tools=${4:?$usage}
case "$arch" in
    aarch64) assemble=(-target aarch64-none-none-elf);;
    x64) assemble=(-target x86_64-unknown-none-elf);;
    rv64) assemble=(-target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax);;
    *) echo "assemble-kernel-boot-set.sh: no early images for $arch" >&2; exit 3;;
esac
. "$here/toolchain.sh"
openssl=$(command -v "${OPENSSL:-openssl}") \
    || { echo "assemble-kernel-boot-set.sh: no openssl on PATH; set OPENSSL" >&2; exit 2; }

mkdir -p "$output" "$tools"
umask 077
identity=$output/identity
rm -rf "$identity"
trap 'rm -rf "$identity"' EXIT

product() {  # <package directory> <scratch name> <product> -> path of the built executable
    local directory
    tarwin_conformance_compile swift build -j 2 -c release --package-path "$1" --scratch-path "$tools/$2" --product "$3" >&2 || exit 1
    # A product that built and cannot be found says nothing about the tree.
    directory=$(tarwin_conformance_compile swift build -j 2 -c release --package-path "$1" --scratch-path "$tools/$2" --show-bin-path) \
        && [[ -x $directory/$3 ]] \
        || { echo "assemble-kernel-boot-set.sh: $3 built and cannot be located" >&2; exit 2; }
    echo "$directory/$3"
}
link=$(product "$tarwin/tarwin-image" tarwin-image tarwin-image-link)
sign=$(product "$tarwin/tarwin-image" tarwin-image tarwin-image-sign)
pack=$(product "$tarwin/tarboot" tarboot-set tarboot-set)
fixture=$(product "$tarwin/tarwin-loader" sign-fixture sign-fixture)

tarwin_conformance_compile "$bin/clang" "${assemble[@]}" -c "$here/guest/EarlyImage.S" -o "$output/early.o"
tarwin_conformance_compile "$bin/ld.lld" -pie -z norelro -z max-page-size=16384 --no-dynamic-linker \
    -T "$tarwin/tarboot/soc/qemu/kernel/early.ld" \
    -o "$output/early.pie" "$output/early.o"

# The identity's chain document is the one sign-fixture writes into the
# archive signature, so the images and the set share a signer.
OPENSSL=$openssl "$fixture" init "$identity" >&2
der() { "$openssl" x509 -in "$identity/$1.pem" -outform DER | base64 | tr -d '\n'; }
root=$(der root)
printf '{"ed25519":["%s","%s"],"mldsa65":["%s","%s"]}' \
    "$(der ed25519)" "$root" "$(der mldsa65)" "$root" >"$output/chain"

train=26.11.1
signed() {  # <role> <unsigned image> <member file>
    "$sign" message "$arch" "$1" "$2" "$output/chain" "$3.message"
    local key
    for key in ed25519 mldsa65; do
        "$openssl" pkeyutl -sign -rawin -inkey "$identity/$key.key" -in "$3.message" -out "$3.$key"
    done
    "$sign" attach "$arch" "$1" "$2" "$output/chain" "$3.ed25519" "$3.mldsa65" "$3"
}
early_image() {  # <role> <member file>
    "$link" "$arch" "$output/early.pie" "$2.unsigned" --train "$train" --role "$1" >"$2.layout"
    signed "$1" "$2.unsigned" "$2"
}
signed kernel "$kernel" "$output/kernel"
early_image system-executable "$output/tessera.init"
early_image system-executable "$output/devicekit.manager"
early_image system-framework "$output/LibTessera"
early_image driver "$output/nvme"

printf '{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}' >"$output/boot.json"
# No system image is built into this set; the member is the root hash a set
# carries for one, here the hash of the kernel image.
"$openssl" dgst -sha256 -binary "$output/kernel" >"$output/system.trfs.root"
rm -f "$output/BOOT.TIR" "$output/BOOT.SIG"
"$pack" "$output/BOOT.TIR" kernel="$output/kernel" boot.json="$output/boot.json" \
    tessera.init="$output/tessera.init" devicekit.manager="$output/devicekit.manager" \
    LibTessera="$output/LibTessera" system.trfs.root="$output/system.trfs.root" \
    drivers/nvme="$output/nvme" >&2
OPENSSL=$openssl "$fixture" sign-set "$identity" "$output/BOOT.TIR" "$output/BOOT.SIG" >&2
OPENSSL=$openssl "$fixture" verify-set "$identity" "$output/BOOT.TIR" "$output/BOOT.SIG" >&2
echo "$output"
