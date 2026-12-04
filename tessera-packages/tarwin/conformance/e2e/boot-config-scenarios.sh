#!/bin/bash
# Run section 6.3 boot-configuration admission end to end through tarboot's
# raw-payload and UEFI chains: a validly signed boot set whose canonical
# configuration boots the test kernel, and validly signed sets whose
# configurations are noncanonical or name a flag or kernel option their
# signature does not allow. The negative sets are signed with the same
# disposable identity as the control, so their refusal is the
# configuration's, never the archive signature's.
#
#   boot-config-scenarios.sh <soc|uefi> <aarch64|x64|rv64> <output directory> [<seconds per boot>]
#
# `soc` is the raw-payload chain (aarch64 and rv64). `uefi` is the
# application chain under EDK II with Secure Boot enforcing (all three
# architectures; rv64 needs the operator's Secure Boot firmware). Exit status
# is 0 only when every boot held, 1 when one did not, 2 when tools or
# firmware are absent, and 3 for a chain this script does not implement.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: boot-config-scenarios.sh <soc|uefi> <aarch64|x64|rv64> <output directory> [<seconds per boot>]"
mode=${1:?$usage}
arch=${2:?$usage}
output=${3:?$usage}
seconds=${4:-180}
case "$mode" in
    soc|uefi);;
    *) echo "$usage" >&2; exit 2;;
esac
case "$arch" in
    aarch64) system=aarch64;;
    rv64) system=riscv64;;
    x64)
        system=x86_64
        if [[ $mode == soc ]]; then
            echo "boot-config-scenarios.sh: section 6.2's SoC chain is aarch64 and rv64; x64 is the UEFI chain" >&2
            exit 3
        fi;;
    *) echo "$usage" >&2; exit 2;;
esac
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"
harness=$here

qemu=${QEMU:-qemu-system-$system}
command -v "$qemu" >/dev/null \
    || { echo "boot-config-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
if [[ $mode == soc ]]; then
    require_tarboot_soc_qemu "$qemu" "$arch"
elif [[ $arch == x64 || $arch == rv64 ]]; then
    # The boot-path test kernel needs QEMU 10.1. x64 also uses QEMU's
    # edk2-x86_64-secure-code.fd image name from that layout.
    require_qemu "$qemu" 10 1
else
    require_qemu "$qemu"
fi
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
pack_configuration VALID_B '{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"B"}'
pack_configuration OPTIONS '{"flags":[],"kernelOptions":[0],"securityVersion":1,"slot":"A"}'
pack_configuration ORDER '{"kernelOptions":[],"flags":[],"securityVersion":1,"slot":"A"}'
pack_configuration UNKNOWN '{"flags":["unknown"],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration DUPLICATE '{"flags":["debug","debug"],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration EXTRA '{"extra":0,"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration WHITESPACE '{"flags": [],"kernelOptions":[],"securityVersion":1,"slot":"A"}'
pack_configuration VERSION_ZERO '{"flags":[],"kernelOptions":[],"securityVersion":01,"slot":"A"}'
pack_configuration SLOT_CASE '{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"a"}'

utc=$(date +%s)
state_dir=$factory
refusal_pattern='^tarboot: the signed boot set is malformed'
if [[ $mode == soc ]]; then
    boot_set() {  # <member name> <console capture>
        TARBOOT_PREBUILT=1 \
            TARBOOT_SET_B="$set/VALID_B.TIR" TARBOOT_SIG_B="$set/VALID_B.SIG" \
            sh "$owner_qemu/run.sh" \
            "$set/$1.TIR" "$set/$1.SIG" "$utc" "$factory" "$seconds" >"$2"
    }
else
    owner_uefi=$tree/tarboot/uefi/qemu
    command -v virt-fw-vars >/dev/null && command -v sbsign >/dev/null && command -v mformat >/dev/null \
        || { echo "boot-config-scenarios.sh: the Secure Boot scenarios need virt-fw-vars, sbsign and mtools on PATH" >&2; exit 2; }
    if [[ $arch == aarch64 ]]; then
        code=${SECURE_FIRMWARE_AARCH64:-}
        [[ -f $code ]] || { echo "boot-config-scenarios.sh: the UEFI scenarios need SECURE_FIRMWARE_AARCH64, an EDK II code image for aarch64 virt built with Secure Boot" >&2; exit 2; }
        vars_name=edk2-arm-vars.fd
        vars_template=$(bash "$harness/qemu-firmware.sh" "$qemu" "$vars_name") \
            || { echo "boot-config-scenarios.sh: no $vars_name for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        vars_file=$vars_template/$vars_name
    elif [[ $arch == x64 ]]; then
        vars_name=edk2-i386-vars.fd
        secure_firmware=$(bash "$harness/qemu-firmware.sh" "$qemu" edk2-x86_64-secure-code.fd) \
            || { echo "boot-config-scenarios.sh: no edk2-x86_64-secure-code.fd for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        code=$secure_firmware/edk2-x86_64-secure-code.fd
        vars_template=$(bash "$harness/qemu-firmware.sh" "$qemu" "$vars_name") \
            || { echo "boot-config-scenarios.sh: no $vars_name for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        vars_file=$vars_template/$vars_name
        if [[ -w /dev/kvm && -z ${GUEST_CPU:-} && -z ${TARBOOT_X64_ACCEL:-} ]]; then
            # QEMU's invented x64 processors do not meet section 5.1; the host
            # processor through KVM may. Explicit operator choices still win.
            export GUEST_CPU=host TARBOOT_X64_ACCEL=kvm
        fi
    else
        # QEMU's stock RISC-V EDK II is not a Secure Boot build; the operator
        # names such a firmware build and its variable-store template.
        code=${SECURE_FIRMWARE_RV64:-}
        vars_file=${SECURE_FIRMWARE_RV64_VARS:-}
        [[ -f $code && -f $vars_file ]] || { echo "boot-config-scenarios.sh: the rv64 UEFI scenarios need SECURE_FIRMWARE_RV64 and SECURE_FIRMWARE_RV64_VARS" >&2; exit 2; }
    fi
    bash "$harness/secure-boot-store.sh" "$output/secure-boot" "$vars_file"
    export EDK2_CODE=$code
    export EDK2_VARS=$output/secure-boot/secure-vars.fd
    export SECURE_BOOT_KEY=$output/secure-boot/secure-boot.key
    export SECURE_BOOT_CERT=$output/secure-boot/secure-boot.pem

    machine=$factory/uefi-machine
    "$openssl" x509 -in "$identity/root.pem" -outform DER -out "$factory/root.der"
    uefi_prebuilt=
    boot_set() {  # <member name> <console capture>
        TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=$uefi_prebuilt sh "$owner_uefi/run.sh" \
            "$factory/root.der" "$machine" \
            "BOOT-A.TIR=$set/$1.TIR" "BOOT-A.SIG=$set/$1.SIG" \
            "BOOT-B.TIR=$set/VALID_B.TIR" "BOOT-B.SIG=$set/VALID_B.SIG" \
            -- "$seconds" >"$2"
        uefi_prebuilt=1
    }
    refusal_pattern='^tarboot: the boot set was refused'
    state_dir=$machine
fi
# The owner harness's offline TPM command reads what protected state the run
# left behind. `here` is still the raw-chain owner directory common.sh used.
# shellcheck source=/dev/null
. "$owner_qemu/tpm.sh"

# The control is the same validly signed empty configuration the production
# boot-set assembler emits. The test kernel independently replays PCR 8 and
# PCR 9, so this boot proves that these exact canonical bytes are what was
# measured before entry.
echo "== canonical empty configuration"
boot_set VALID "$output/console.valid"
grep -q '^BOOT-TEST PASS' "$output/console.valid" && grep -q '^  slot=A' "$output/console.valid" \
    || { echo "boot-config-scenarios.sh: the canonical configuration did not reach the slot-A kernel's PASS" >&2; exit 1; }

# `debug` is the one flag this train's release signatures admit. Booting it
# is the positive control for the flag-policy negatives below: without it, a
# tarboot that refused every flag would look exactly like one applying the
# signature's allowance.
echo "== canonical debug configuration"
boot_set DEBUG "$output/console.debug"
grep -q '^BOOT-TEST PASS' "$output/console.debug" && grep -q '^  slot=A' "$output/console.debug" \
    || { echo "boot-config-scenarios.sh: the admissible debug flag did not reach the slot-A kernel's PASS" >&2; exit 1; }

# A negative configuration is refused on each of slot A's three tries, with
# no kernel entered from A and no signature or rollback diagnostic: the
# archive and its security version are valid. The correctly signed slot-B
# control then boots exactly once, proving both that the machine remained
# bootable and that the three refusals were charged to A as section 6.5
# requires. Only then is the difference from the control evidence of
# configuration admission rather than of a broken boot.
refused_as_configuration() {  # <member name> <why>
    local name=$1 why=$2 console=$output/console.$name refusals fallbacks passes state
    echo "== $why"
    boot_set "$name" "$console"
    refusals=$(grep -c "$refusal_pattern" "$console" || true)
    ((refusals == 3)) || {
        echo "boot-config-scenarios.sh: $why produced $refusals configuration refusals, not one on each slot-A try" >&2
        return 1
    }
    fallbacks=$(grep -c 'TARWIN-B0003' "$console" || true)
    ((fallbacks == 1)) || {
        echo "boot-config-scenarios.sh: $why produced $fallbacks exhausted-slot fallbacks, not one" >&2
        return 1
    }
    passes=$(grep -c '^BOOT-TEST PASS' "$console" || true)
    ((passes == 1)) && grep -q '^  slot=B' "$console" || {
        echo "boot-config-scenarios.sh: $why did not fall back to exactly one passing slot-B kernel" >&2
        return 1
    }
    ! grep -q '^BOOT-TEST FAIL' "$console" \
        || { echo "boot-config-scenarios.sh: $why reached a failing kernel" >&2; return 1; }
    if grep -q 'TARWIN-B000[12]' "$console"; then
        echo "boot-config-scenarios.sh: $why was refused as a bad signature or rollback, not as configuration" >&2
        return 1
    fi
    state=$(tpm_offline "$state_dir" state)
    [[ $state == 'active=B a=0- b=2- recovery=0 floor=1' ]] || {
        echo "boot-config-scenarios.sh: $why did not leave the spent-A/fallback-B protected state: $state" >&2
        return 1
    }
}

failures=0
refused_as_configuration OPTIONS 'a kernel option no signature allows' || failures=$((failures + 1))
refused_as_configuration ORDER 'a noncanonical member order' || failures=$((failures + 1))
refused_as_configuration UNKNOWN 'a flag no signature allows' || failures=$((failures + 1))
refused_as_configuration DUPLICATE 'a repeated flag' || failures=$((failures + 1))
refused_as_configuration EXTRA 'a member outside the closed configuration object' || failures=$((failures + 1))
refused_as_configuration WHITESPACE 'whitespace outside the canonical spelling' || failures=$((failures + 1))
refused_as_configuration VERSION_ZERO 'a noncanonical security-version integer' || failures=$((failures + 1))
refused_as_configuration SLOT_CASE 'a noncanonical slot spelling' || failures=$((failures + 1))
((failures == 0)) || { echo "boot-config-scenarios.sh: $failures checks failed" >&2; exit 1; }
echo "boot-config-scenarios.sh: section 6.3 boot-configuration admission held"
