#!/bin/sh
# Regenerate tests/TarbootTests/SignedBootSet (BOOT.TIR, BOOT.SIG and
# test-enrollment.pub): a complete signed boot set whose kernel and early
# images are native aarch64 images of their roles, produced by the same
# production pipeline a booted set is (tarwin-image-link, tarwin-image-sign
# and tarboot-set, signed by tarwin-loader's disposable sign-fixture
# identity). The member machine code is a synthetic stand-in, as early.S is
# in the boot-path test: the fixture is host evidence for archive, image and
# signature inspection and authentication, never a kernel that runs.
#
# Run from anywhere:
#   sh tests/regen-signed-boot-set.sh <work directory>
#
# Tools come from swift build in this repository; openssl must be an OpenSSL
# with ML-DSA (OPENSSL names it). The fixture's certificate validity window
# is the day of the run: after regenerating, read the enrollment's earliest
# and latest seconds (TQE1, then two little-endian u64) and set fixtureTime
# in BootSignatureAuthenticationTests and KernelImageAuthenticationTests to
# an instant inside.
set -eu
usage='usage: regen-signed-boot-set.sh <work directory>'
work=${1:?$usage}
here=$(cd "$(dirname "$0")" && pwd)
tarwin=$(cd "$here/../../.." && pwd)
. "$here/../swiftq.sh"
openssl=$(command -v "${OPENSSL:-openssl}") || {
  echo "regen-signed-boot-set.sh: no openssl on PATH (set OPENSSL)" >&2; exit 2; }
"$openssl" list -signature-algorithms 2>/dev/null | grep -q 'ML-DSA-65' || {
  echo "regen-signed-boot-set.sh: $openssl has no ML-DSA-65" >&2; exit 2; }
mkdir -p "$work"
work=$(cd "$work" && pwd)
umask 077

tool() { # package directory, product -> path of the built executable
  tarboot_swiftq swift build -j 2 -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --product "$2" >&2
  echo "$(tarboot_swiftq swift build -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --show-bin-path)/$2"
}
link=$(tool "$tarwin/tarwin-image" tarwin-image-link)
sign=$(tool "$tarwin/tarwin-image" tarwin-image-sign)
pack=$(tool "$tarwin/tarboot" tarboot-set)
fixture=$(tool "$tarwin/tarwin-loader" sign-fixture)

cd "$work"
# The kernel's entry halts; one relocated pointer and one writable word give
# the image its one relative relocation and its data class.
cat > kernel.S <<'SRC'
        .section .text.startup, "ax"
        .globl  _start
_start:
1:      wfe
        b       1b
        .section .text, "ax"
kernel_body:
        ret
        .section .rodata, "a"
kernel_banner:
        .byte 7
        .section .data.rel.ro, "aw"
        .quad _start
        .section .data, "aw"
        .quad 0
        .section .bss, "aw", %nobits
        .skip 16
SRC
cat > member.S <<'SRC'
        .section .text.startup, "ax"
        .globl  _start
_start:
1:      wfe
        b       1b
SRC
cat > link.ld <<'SRC'
ENTRY(_start)
SECTIONS
{
  . = 0x4000;
  .text.startup : { KEEP(*(.text.startup)) }
  .text : { *(.text .text.*) }
  . = ALIGN(16384);
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(16384);
  .data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) *(.got .got.*) }
  . = ALIGN(16384);
  .data : { *(.data .data.*) }
  .bss : { *(.bss .bss.*) *(COMMON) }
  . = ALIGN(16384);
  .rela.dyn : { *(.rela .rela.*) }
  . = ALIGN(16384);
  .dynamic : { *(.dynamic) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  /DISCARD/ : { *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.interp) *(.ARM.attributes) *(.riscv.attributes) *(.swift_modhash) }
}
SRC
tarboot_swiftq clang -target aarch64-unknown-elf -c kernel.S -o kernel.o
tarboot_swiftq clang -target aarch64-unknown-elf -c member.S -o member.o
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T link.ld \
  -o kernel.pie kernel.o
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T link.ld \
  -o member.pie member.o

# A disposable identity; its chain document signs every member and the set.
rm -rf identity
trap 'rm -rf identity' EXIT
OPENSSL=$openssl "$fixture" init identity >&2
"$fixture" enroll identity test-enrollment.pub
der() { "$openssl" x509 -in "identity/$1.pem" -outform DER | base64 | tr -d '\n'; }
root=$(der root)
printf '{"ed25519":["%s","%s"],"mldsa65":["%s","%s"]}' \
  "$(der ed25519)" "$root" "$(der mldsa65)" "$root" > chain

train=26.11.1
image() { # role, static link, member file
  "$link" aarch64 "$2" "$3.unsigned" --train $train --role "$1" > "$3.layout"
  "$sign" message aarch64 "$1" "$3.unsigned" chain "$3.message"
  for key in ed25519 mldsa65; do
    "$openssl" pkeyutl -sign -rawin -inkey "identity/$key.key" -in "$3.message" \
      -out "$3.$key"
  done
  "$sign" attach aarch64 "$1" "$3.unsigned" chain "$3.ed25519" "$3.mldsa65" "$3"
}
image kernel kernel.pie kernel
image system-executable member.pie tessera.init
image system-executable member.pie devicekit.manager
image system-framework member.pie LibTessera
image driver member.pie nvme

printf '{"flags":["debug"],"kernelOptions":[],"securityVersion":1,"slot":"A"}' > boot.json
"$openssl" dgst -sha256 -binary kernel > system.trfs.root
"$pack" BOOT.TIR --complete --driver drivers/nvme kernel=kernel boot.json=boot.json \
  tessera.init=tessera.init devicekit.manager=devicekit.manager \
  LibTessera=LibTessera system.trfs.root=system.trfs.root drivers/nvme=nvme
OPENSSL=$openssl "$fixture" sign-set identity BOOT.TIR BOOT.SIG >&2
OPENSSL=$openssl "$fixture" verify-set identity BOOT.TIR BOOT.SIG >&2
cp BOOT.TIR BOOT.SIG test-enrollment.pub "$here/TarbootTests/SignedBootSet/"
echo "regenerated SignedBootSet; set fixtureTime inside the enrollment window:" >&2
python3 - "$work/test-enrollment.pub" <<'PYEOF' >&2
import struct, sys
d = open(sys.argv[1], 'rb').read()
earliest, latest = struct.unpack('<QQ', d[4:20])
print("  earliest", earliest, "latest", latest, "midpoint", (earliest + latest) // 2)
PYEOF
