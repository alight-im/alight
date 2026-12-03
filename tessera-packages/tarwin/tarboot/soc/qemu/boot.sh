#!/bin/sh
# Boot a complete section 6.3 boot set through tarboot's raw aarch64 payload
# on QEMU `virt`, to the kernel's first instruction and beyond:
#
#   boot.sh <work directory> [<seconds>]
#
# 1. builds the payload and the boot-path test kernel (kernel/),
# 2. links every image with tarwin-image-link and signs it (note 2) under a
#    fresh disposable QEMU-only identity (tarwin-loader's sign-fixture makes
#    the identity; tarwin-image-sign prepares the message, openssl signs it),
# 3. packs the boot set with tarboot-set and signs the archive,
# 4. runs the payload twice (run.sh) and requires the kernel's own verdict,
#    `BOOT-TEST PASS`, both times, at two different placements (section 7.6).
#
# Exit status 0 only then. Needs what run.sh needs, plus an OpenSSL with
# ML-DSA (3.5 or later) as `openssl` on PATH or named by OPENSSL.
set -eu
work=${1:?usage: boot.sh <work directory> [<seconds>]}
seconds=${2:-180}
here=$(cd "$(dirname "$0")" && pwd)
tarwin=$(cd "$here/../../.." && pwd)
openssl=${OPENSSL:-openssl}
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
work=$(cd "$work" && pwd)
build=$work/build set=$work/set
rm -rf "$set" && mkdir -p "$set"
umask 077

tool() { # package directory, product -> path of the built executable
  nice -n 10 swift build -j 2 -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --product "$2" >&2
  echo "$(swift build -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --show-bin-path)/$2"
}
link=$(tool "$tarwin/tarwin-image" tarwin-image-link)
sign=$(tool "$tarwin/tarwin-image" tarwin-image-sign)
pack=$(tool "$tarwin/tarboot" tarboot-set)
fixture=$(tool "$tarwin/tarwin-loader" sign-fixture)

# The payload, and with it the Embedded Swift modules the kernel imports.
"$here/../build.sh" aarch64 "$build"
triple=aarch64-none-none-elf
nice -n 10 "$swiftc" -target $triple -enable-experimental-feature Embedded \
  -enable-experimental-feature RawLayout -enable-builtin-module -wmo -O \
  -Xfrontend -disable-stack-protector -parse-as-library -I "$build" -no-allocations \
  -module-name BootTestKernel -c -o "$set/kernel.o" \
  "$here/../Runtime.swift" "$here/../Console.swift" "$here/kernel/Main.swift"
clang -target $triple -c "$here/kernel/Entry.S" -o "$set/kernel-entry.o"
ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T "$here/kernel/kernel.ld" \
  -o "$set/kernel.pie" "$set/kernel-entry.o" "$set/kernel.o"
clang -target $triple -c "$here/kernel/early.S" -o "$set/early.o"
ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T "$here/kernel/early.ld" \
  -o "$set/early.pie" "$set/early.o"

# A disposable identity; its chain document is the one sign-fixture writes
# into the archive signature, so the kernel and the set share a signer.
identity=$work/identity
rm -rf "$identity"
trap 'rm -rf "$identity"' EXIT
OPENSSL=$openssl "$fixture" init "$identity" >&2
der() { "$openssl" x509 -in "$identity/$1.pem" -outform DER | base64 | tr -d '\n'; }
root=$(der root)
printf '{"ed25519":["%s","%s"],"mldsa65":["%s","%s"]}' \
  "$(der ed25519)" "$root" "$(der mldsa65)" "$root" > "$set/chain"

train=26.11.1
image() { # role, static link, member file
  "$link" aarch64 "$2" "$3.unsigned" --train $train --role "$1" > "$3.layout"
  "$sign" message aarch64 "$1" "$3.unsigned" "$set/chain" "$3.message"
  for key in ed25519 mldsa65; do
    "$openssl" pkeyutl -sign -rawin -inkey "$identity/$key.key" -in "$3.message" \
      -out "$3.$key"
  done
  "$sign" attach aarch64 "$1" "$3.unsigned" "$set/chain" "$3.ed25519" "$3.mldsa65" "$3"
}
image kernel "$set/kernel.pie" "$set/kernel"
image system-executable "$set/early.pie" "$set/tessera.init"
image system-executable "$set/early.pie" "$set/devicekit.manager"
image system-framework "$set/early.pie" "$set/LibTessera"
image driver "$set/early.pie" "$set/nvme"
# The test kernel's one relocation is the slot it checks; any other would be
# a pointer it would follow with the MMU off.
grep -q 'relative relocations 1$' "$set/kernel.layout" || {
  echo "boot.sh: the test kernel must carry exactly one relative relocation" >&2; exit 1; }

printf '{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}' > "$set/boot.json"
# There is no system image in this test; the member is the root hash a real
# set would carry for one, here the hash of the kernel image.
"$openssl" dgst -sha256 -binary "$set/kernel" > "$set/system.trfs.root"
"$pack" "$set/BOOT.TIR" kernel="$set/kernel" boot.json="$set/boot.json" \
  tessera.init="$set/tessera.init" devicekit.manager="$set/devicekit.manager" \
  LibTessera="$set/LibTessera" system.trfs.root="$set/system.trfs.root" \
  drivers/nvme="$set/nvme"
rm -f "$set/BOOT.SIG"
OPENSSL=$openssl "$fixture" sign-set "$identity" "$set/BOOT.TIR" "$set/BOOT.SIG" >&2

utc=$(date +%s)
bases=
for round in 1 2; do
  TARBOOT_PREBUILT=1 "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" "$utc" "$work" "$seconds" \
    > "$work/console.$round"
  cat "$work/console.$round"
  grep -q '^BOOT-TEST PASS' "$work/console.$round" || {
    echo "boot.sh: round $round did not reach the kernel's PASS" >&2; exit 1; }
  bases="$bases $(grep -E 'kernel-(physical|virtual)=' "$work/console.$round" | tr -d ' \r\n')"
done
# shellcheck disable=SC2086
set -- $bases
[ "$1" != "$2" ] || { echo "boot.sh: both boots placed the kernel identically" >&2; exit 1; }
echo "boot.sh: two boots to kernel entry at different placements"
