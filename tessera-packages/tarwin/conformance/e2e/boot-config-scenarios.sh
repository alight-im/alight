#!/bin/bash
# Run section 6.3 boot-configuration admission end to end through tarboot's
# raw-payload chain: a validly signed boot set whose canonical configuration
# boots the test kernel, and validly signed sets whose configurations are
# noncanonical or name a flag or kernel option their signature does not
# allow. The negative sets are signed with the same disposable identity as
# the control, so their refusal is the configuration's, never the archive
# signature's.
#
#   boot-config-scenarios.sh soc <aarch64|rv64> <output directory> [<seconds per boot>]
#
# x64 has no raw-payload chain (its section 6.2 chain is UEFI); the UEFI form
# of this scenario is not yet implemented. Exit status is 0 only when every
# boot held, 1 when one did not, 2 when tools or firmware are absent, and 3
# for a chain this script does not implement.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: boot-config-scenarios.sh soc <aarch64|rv64> <output directory> [<seconds per boot>]"
mode=${1:?$usage}
arch=${2:?$usage}
output=${3:?$usage}
seconds=${4:-180}
case "$mode" in
    soc);;
    uefi) echo "boot-config-scenarios.sh: the UEFI boot-configuration scenario is not implemented" >&2; exit 3;;
    *) echo "$usage" >&2; exit 2;;
esac
case "$arch" in
    aarch64) system=aarch64;;
    rv64) system=riscv64;;
    x64) echo "boot-config-scenarios.sh: section 6.2's SoC chain is aarch64 and rv64; x64 is the UEFI chain" >&2; exit 3;;
    *) echo "$usage" >&2; exit 2;;
esac
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

qemu=${QEMU:-qemu-system-$system}
command -v "$qemu" >/dev/null \
    || { echo "boot-config-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
require_tarboot_soc_qemu "$qemu" "$arch"
command -v python3 >/dev/null \
    || { echo "boot-config-scenarios.sh: no python3 on PATH" >&2; exit 2; }
command -v swtpm >/dev/null \
    || { echo "boot-config-scenarios.sh: no swtpm on PATH" >&2; exit 2; }
command -v "${OPENSSL:-openssl}" >/dev/null \
    || { echo "boot-config-scenarios.sh: no ${OPENSSL:-openssl} on PATH" >&2; exit 2; }

# Build and boot one state of the tree even when the workspace moves under a
# long run. The scenario needs tarboot's owner harness and the image tools.
snapshot_paths=(
    tessera-packages/tarwin/tarboot
    tessera-packages/tarwin/tarwin-image
)
snapshot_scenario_exec boot-config-scenarios.sh "$output" "$mode" "$arch" "$output" "$seconds"

# tarboot's owner scripts start their build scripts by path, and a Cairn
# workspace does not carry the executable bit. Run them from a copy that has
# it, beside links to the Tarwin packages their SwiftPM tools build against.
tree=$output/tree
rm -rf "$tree"
mkdir -p "$tree"
for package in "$here"/../../*/; do
    package=$(CDPATH= cd -- "$package" && pwd)
    name=${package##*/}
    if [[ $name == tarboot ]]; then
        mkdir "$tree/tarboot"
        cp -R "$package/Package.swift" "$package/Sources" "$package/soc" \
            "$package/tests" "$package/uefi" "$tree/tarboot/"
        find "$tree/tarboot" -name '*.sh' -exec chmod +x {} +
    else
        ln -s "$package" "$tree/$name"
    fi
done

export PATH="$bin:$PATH"
export TARBOOT_ARCH=$arch
export EMBEDDED_SWIFTC=$swiftc
export QEMU=$qemu

# Build tarboot's payload, boot-path test kernel and signed members once with
# the owner harness's own preparation. Keeping the disposable identity alive
# in this shell is what lets the negative configurations be signed correctly:
# their archives authenticate, and only configuration admission can refuse
# them. The owner harness's exit trap still destroys the private keys.
factory=$output/factory
mkdir -p "$factory"
owner_qemu=$tree/tarboot/soc/qemu
work=$factory
here=$owner_qemu
# shellcheck source=/dev/null
. "$owner_qemu/common.sh"
prepare

# Pack one boot set with an exactly supplied boot.json. This is common.sh's
# inventory and signing path; only the configuration bytes differ.
pack_configuration() {  # <member name> <exact boot.json bytes>
    local name=$1 configuration=$2
    printf '%s' "$configuration" >"$set/boot.json"
    "$pack" "$set/$name.TIR" kernel="$set/kernel" boot.json="$set/boot.json" \
        tessera.init="$set/tessera.init" devicekit.manager="$set/devicekit.manager" \
        LibTessera="$set/LibTessera" system.trfs.root="$set/system.trfs.root" \
        drivers/nvme="$set/nvme" dtoverlays/boot-test="$set/overlay.dtbo"
    rm -f "$set/$name.SIG"
    OPENSSL=$openssl "$fixture" sign-set "$identity" "$set/$name.TIR" "$set/$name.SIG" >&2
}

pack_configuration VALID '{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration DEBUG '{"flags":["debug"],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration OPTIONS '{"flags":[],"kernelOptions":[0],"securityVersion":1,"slot":"A"}'
pack_configuration ORDER '{"kernelOptions":[],"flags":[],"securityVersion":1,"slot":"A"}'
pack_configuration UNKNOWN '{"flags":["unknown"],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration DUPLICATE '{"flags":["debug","debug"],"kernelOptions":[],"securityVersion":1,"slot":"A"}'

utc=$(date +%s)
boot_set() {  # <member name> <console capture>
    TARBOOT_PREBUILT=1 sh "$owner_qemu/run.sh" \
        "$set/$1.TIR" "$set/$1.SIG" "$utc" "$factory" "$seconds" >"$2"
}

# The control is the same validly signed empty configuration the production
# boot-set assembler emits. The test kernel independently replays PCR 8 and
# PCR 9, so this boot proves that these exact canonical bytes are what was
# measured before entry.
echo "== canonical empty configuration"
boot_set VALID "$output/console.valid"
grep -q '^BOOT-TEST PASS' "$output/console.valid" \
    || { echo "boot-config-scenarios.sh: the canonical configuration did not reach the kernel's PASS" >&2; exit 1; }

# `debug` is the one flag this train's release signatures admit. Booting it
# is the positive control for the flag-policy negatives below: without it, a
# tarboot that refused every flag would look exactly like one applying the
# signature's allowance.
echo "== canonical debug configuration"
boot_set DEBUG "$output/console.debug"
grep -q '^BOOT-TEST PASS' "$output/console.debug" \
    || { echo "boot-config-scenarios.sh: the admissible debug flag did not reach the kernel's PASS" >&2; exit 1; }

# A negative configuration is refused on each of the slot's three tries, with
# no kernel entered and no signature or rollback diagnostic: the archive and
# its security version are valid. Only then is the difference from the
# control evidence of configuration admission rather than of a broken boot.
refused_as_configuration() {  # <member name> <why>
    local name=$1 why=$2 console=$output/console.$name refusals
    echo "== $why"
    boot_set "$name" "$console"
    ! grep -q '^BOOT-TEST' "$console" \
        || { echo "boot-config-scenarios.sh: $why entered a kernel" >&2; return 1; }
    refusals=$(grep -c '^tarboot: the signed boot set is malformed' "$console" || true)
    ((refusals == 3)) || {
        echo "boot-config-scenarios.sh: $why produced $refusals configuration refusals, not one on each try" >&2
        return 1
    }
    grep -q '^tarboot: stopped' "$console" \
        || { echo "boot-config-scenarios.sh: $why did not stop after the slot's tries" >&2; return 1; }
    if grep -q 'TARWIN-B000[12]' "$console"; then
        echo "boot-config-scenarios.sh: $why was refused as a bad signature or rollback, not as configuration" >&2
        return 1
    fi
}

failures=0
refused_as_configuration OPTIONS 'a kernel option no signature allows' || failures=$((failures + 1))
refused_as_configuration ORDER 'a noncanonical member order' || failures=$((failures + 1))
refused_as_configuration UNKNOWN 'a flag no signature allows' || failures=$((failures + 1))
refused_as_configuration DUPLICATE 'a repeated flag' || failures=$((failures + 1))
((failures == 0)) || { echo "boot-config-scenarios.sh: $failures checks failed" >&2; exit 1; }
echo "boot-config-scenarios.sh: section 6.3 boot-configuration admission held"
