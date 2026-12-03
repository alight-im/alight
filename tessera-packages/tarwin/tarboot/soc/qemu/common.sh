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
tarwin=$(cd "$here/../../.." && pwd)
openssl=${OPENSSL:-openssl}
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
work=$(cd "$work" && pwd)
build=$work/build set=$work/set identity=$work/identity
umask 077

tool() { # package directory, product -> path of the built executable
  nice -n 10 swift build -j 2 -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --product "$2" >&2
  echo "$(swift build -c release --package-path "$1" --scratch-path "$work/tools/$2" \
    --show-bin-path)/$2"
}

prepare() {
rm -rf "$set" && mkdir -p "$set"
link=$(tool "$tarwin/tarwin-image" tarwin-image-link)
sign=$(tool "$tarwin/tarwin-image" tarwin-image-sign)
pack=$(tool "$tarwin/tarboot" tarboot-set)
fixture=$(tool "$tarwin/tarwin-loader" sign-fixture)

# The payload, and with it the Embedded Swift modules the kernel imports.
"$here/../build.sh" aarch64 "$build"
triple=aarch64-none-none-elf
# Like the payload, the kernel is entered with the MMU off: no unaligned access.
nice -n 10 "$swiftc" -Xcc -mstrict-align -target $triple -enable-experimental-feature Embedded \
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
# There is no system image in this test; the member is the root hash a real
# set would carry for one, here the hash of the kernel image.
"$openssl" dgst -sha256 -binary "$set/kernel" > "$set/system.trfs.root"
}

pack_set() { # name, slot (A, B or recovery), security version, [kernel image]
  printf '{"flags":[],"kernelOptions":[],"securityVersion":%s,"slot":"%s"}' "$3" "$2" \
    > "$set/boot.json"
  "$pack" "$set/$1.TIR" kernel="${4:-$set/kernel}" boot.json="$set/boot.json" \
    tessera.init="$set/tessera.init" devicekit.manager="$set/devicekit.manager" \
    LibTessera="$set/LibTessera" system.trfs.root="$set/system.trfs.root" \
    drivers/nvme="$set/nvme"
  rm -f "$set/$1.SIG"
  OPENSSL=$openssl "$fixture" sign-set "$identity" "$set/$1.TIR" "$set/$1.SIG" >&2
}
