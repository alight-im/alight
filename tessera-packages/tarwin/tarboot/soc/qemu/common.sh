# Shared by boot.sh and slots.sh (sourced, not run): build the tools, the
# payload, the boot-path test kernel and the signed images of one boot set,
# and pack signed boot sets from them.
#
# The caller sets `work` (a directory) and `here` (this directory) and may
# set OPENSSL and EMBEDDED_SWIFTC. After `prepare`, `pack_set <name> <slot>
# <security version> [<kernel image>]` writes $set/<name>.TIR and
# $set/<name>.SIG, where <slot> is A, B or recovery; the kernel member is
# the test kernel unless another signed image is named. `image <role>
# <static link> <output>` links and signs one image.
#
# TARBOOT_ARCH names the architecture, aarch64 (the default), rv64 or x64.
# x64 is the UEFI chain: there is no raw payload for it, so only the
# Embedded Swift modules the test kernel imports are compiled here.
tarwin=$(cd "$here/../../.." && pwd)
. "$here/../../swiftq.sh"
arch=${TARBOOT_ARCH:-aarch64}
case $arch in
  aarch64) triple=aarch64-none-none-elf asmtriple=aarch64-none-none-elf
    machine_flags="-Xcc -mstrict-align" assemble= ;;
  rv64) triple=riscv64-none-none-eabi asmtriple=riscv64-unknown-elf
    machine_flags="-Xcc -mstrict-align -Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0"
    assemble="-march=rv64gc -mabi=lp64d -mno-relax" ;;
  x64) triple=x86_64-unknown-none-elf asmtriple=x86_64-unknown-none-elf
    machine_flags= assemble= ;;
  *) echo "common.sh: no test kernel for $arch" >&2; exit 2 ;;
esac
# Resolve the provider once: the signing fixture wants an executable it can
# name, which a bare word depending on the caller's working directory is not.
openssl=$(command -v "${OPENSSL:-openssl}") || {
  echo "common.sh: no openssl on PATH (set OPENSSL)" >&2; exit 2; }
# Signing is hybrid Ed25519 and ML-DSA-65 (section 7.1 note 2). OpenSSL
# gained ML-DSA in 3.5; an older one only fails the fixture's key generation
# far into the build, so refuse it here.
"$openssl" list -signature-algorithms 2>/dev/null | grep -q 'ML-DSA-65' || {
  echo "common.sh: $openssl has no ML-DSA-65 (need OpenSSL 3.5 or later; set OPENSSL)" >&2
  exit 2; }
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
work=$(cd "$work" && pwd)
build=$work/build set=$work/set identity=$work/identity
umask 077

tool() { # package directory, product -> path of the built executable
  tarboot_swiftq nice -n 10 swift build -j 2 -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --product "$2" >&2
  echo "$(tarboot_swiftq swift build -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --show-bin-path)/$2"
}

prepare() {
rm -rf "$set" && mkdir -p "$set"
link=$(tool "$tarwin/tarwin-image" tarwin-image-link)
sign=$(tool "$tarwin/tarwin-image" tarwin-image-sign)
pack=$(tool "$tarwin/tarboot" tarboot-set)
fixture=$(tool "$tarwin/tarwin-loader" sign-fixture)

# The payload, and with it the Embedded Swift modules the kernel imports.
# x64 is a UEFI architecture, so it has no raw payload; compile the same
# modules for the test kernel here.
if [ "$arch" = x64 ]; then
  mkdir -p "$build"
  flags="-target $triple -enable-experimental-feature Embedded -enable-experimental-feature RawLayout
    -enable-builtin-module -wmo -O -Xfrontend -disable-stack-protector -parse-as-library -I $build"
  module() { # name, extra flags, sources...
    name=$1 extra=$2
    shift 2
    # shellcheck disable=SC2086
    tarboot_swiftq nice -n 10 "$swiftc" $flags $extra -module-name "$name" -emit-module \
      -emit-module-path "$build/$name.swiftmodule" "$@"
  }
  module KCore -no-allocations "$tarwin"/kcore/Sources/KCore/*.swift
  module TarwinBoot -no-allocations "$tarwin"/tarwin-boot/Sources/TarwinBoot/*.swift
  module TarwinSecurity "" "$tarwin"/tarwin-security/Sources/TarwinSecurity/*.swift
  module Tarboot -no-allocations "$here"/../Sources/Tarboot/*.swift \
    "$here"/../Sources/Tarboot/BootLoader/*.swift "$here"/../Sources/Tarboot/Signing/*.swift
else
  sh "$here/../build.sh" "$arch" "$build"
fi
# Like the payload on aarch64 and rv64, the kernel is entered with translation
# off there: no unaligned access. x64 keeps its identity map on and has no such
# rule, so its machine flags are empty.
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" $machine_flags -target $triple -enable-experimental-feature Embedded \
  -enable-experimental-feature RawLayout -enable-builtin-module -wmo -O \
  -Xfrontend -disable-stack-protector -parse-as-library -I "$build" -no-allocations \
  -module-name BootTestKernel -c -o "$set/kernel.o" \
  "$here/../Runtime.swift" "$here/../Console.swift" "$here/kernel/Main.swift"
tarboot_swiftq clang -target $asmtriple $assemble -c "$here/kernel/Entry.S" -o "$set/kernel-entry.o"
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T "$here/kernel/kernel.ld" \
  -o "$set/kernel.pie" "$set/kernel-entry.o" "$set/kernel.o"
tarboot_swiftq clang -target $asmtriple $assemble -c "$here/kernel/early.S" -o "$set/early.o"
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=16384 --no-dynamic-linker -T "$here/kernel/early.ld" \
  -o "$set/early.pie" "$set/early.o"

# A disposable identity; its chain document is the one sign-fixture writes
# into the archive signature, so the kernel and the set share a signer.
rm -rf "$identity"
trap 'rm -rf "$identity"' EXIT
OPENSSL=$openssl "$fixture" init "$identity" >&2
der() { "$openssl" x509 -in "$identity/$1.pem" -outform DER | base64 | tr -d '\n'; }
root=$(der root)
printf '{"ed25519":["%s","%s"],"mldsa65":["%s","%s"]}' \
  "$(der ed25519)" "$root" "$(der mldsa65)" "$root" > "$set/chain"

train=26.11.1
image() { # role, static link, member file
  "$link" "$arch" "$2" "$3.unsigned" --train $train --role "$1" > "$3.layout"
  "$sign" message "$arch" "$1" "$3.unsigned" "$set/chain" "$3.message"
  for key in ed25519 mldsa65; do
    "$openssl" pkeyutl -sign -rawin -inkey "$identity/$key.key" -in "$3.message" \
      -out "$3.$key"
  done
  "$sign" attach "$arch" "$1" "$3.unsigned" "$set/chain" "$3.ed25519" "$3.mldsa65" "$3"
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
# There is no system image in this test; the member is the root hash a real
# set would carry for one, here the hash of the kernel image.
"$openssl" dgst -sha256 -binary "$set/kernel" > "$set/system.trfs.root"
# The platform's device-tree overlay (section 6.3): the test kernel requires
# what it adds in the tree a raw payload hands it.
python3 "$here/overlay.py" "$set/overlay.dtbo"
}

pack_set() { # name, slot (A, B or recovery), security version, [kernel image], [flags]
  printf '{"flags":[%s],"kernelOptions":[],"securityVersion":%s,"slot":"%s"}' "${5:-}" "$3" "$2" \
    > "$set/boot.json"
  "$pack" "$set/$1.TIR" --complete --driver drivers/nvme kernel="${4:-$set/kernel}" boot.json="$set/boot.json" \
    tessera.init="$set/tessera.init" devicekit.manager="$set/devicekit.manager" \
    LibTessera="$set/LibTessera" system.trfs.root="$set/system.trfs.root" \
    drivers/nvme="$set/nvme" dtoverlays/boot-test="$set/overlay.dtbo"
  rm -f "$set/$1.SIG"
  OPENSSL=$openssl "$fixture" sign-set "$identity" "$set/$1.TIR" "$set/$1.SIG" >&2
}
