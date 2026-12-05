#!/bin/bash
# Run tarboot's own section 6.5 machine scenarios from the end-to-end tree:
# slot fallback as tries are spent, confirmation, anti-rollback, recovery by
# request or key, and the stop when nothing bootable remains.
#
#   slot-scenarios.sh <soc|uefi> <aarch64|x64|rv64> <output directory> [<seconds per scenario>]
#
# `soc` is tarboot's raw payload chain (aarch64 and rv64). `uefi` is the
# application chain under EDK II with Secure Boot enforcing. aarch64, x64 and
# rv64 run; rv64 needs the operator's Secure Boot firmware. The output
# directory keeps the machine
# consoles and the offline TPM state of the last scenario.
#
# Exit status is the owner suite's: 0 only when every scenario held, 1 when
# one did not, 2 when the tools or firmware the machine needs are absent, 3
# for a chain the tree does not implement.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: slot-scenarios.sh <soc|uefi> <aarch64|x64|rv64> <output directory> [<seconds per scenario>]"
mode=${1:?$usage}
arch=${2:?$usage}
output=${3:?$usage}
seconds=${4:-900}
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
            echo "slot-scenarios.sh: section 6.2's SoC chain is aarch64 and rv64; x64 is the UEFI chain" >&2
            exit 3
        fi;;
    *) echo "$usage" >&2; exit 2;;
esac
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

qemu=${QEMU:-qemu-system-$system}
command -v "$qemu" >/dev/null \
    || { echo "slot-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
if [[ $mode == soc ]]; then
    require_tarboot_soc_qemu "$qemu" "$arch"
elif [[ $arch == x64 || $arch == rv64 ]]; then
    # The boot-path test kernel needs QEMU 10.1. x64 also uses QEMU's
    # edk2-x86_64-secure-code.fd image name from that layout.
    require_qemu "$qemu" 10 1
else
    require_qemu "$qemu"
fi
command -v swtpm >/dev/null \
    || { echo "slot-scenarios.sh: no swtpm on PATH" >&2; exit 2; }
command -v python3 >/dev/null \
    || { echo "slot-scenarios.sh: no python3 on PATH" >&2; exit 2; }
command -v "${OPENSSL:-openssl}" >/dev/null \
    || { echo "slot-scenarios.sh: no ${OPENSSL:-openssl} on PATH" >&2; exit 2; }

# These scenarios build and boot for long enough that a workspace sync or a
# remount underneath them would mix two trees. As in run.sh, execute the
# copy snapshot-tree.sh made; the copy's own script is the one that reads
# tarboot and its package dependencies. Their owner harness also builds the
# kernel-image tools, which are not one of tarboot's package dependencies.
snapshot_paths=(
    tessera-packages/tarwin/tarboot
    tessera-packages/tarwin/tarwin-image
)
snapshot_scenario_exec slot-scenarios.sh "$output" "$mode" "$arch" "$output" "$seconds"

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

environment=(
    "PATH=$bin:$PATH"
    "TARBOOT_ARCH=$arch"
    "EMBEDDED_SWIFTC=$swiftc"
    "QEMU=$qemu"
)
if [[ $arch == x64 && -w /dev/kvm && -z ${GUEST_CPU:-} && -z ${TARBOOT_X64_ACCEL:-} ]]; then
    # QEMU's invented x64 processors do not meet section 5.1; the host
    # processor through KVM may. The operator's GUEST_CPU and accelerator
    # choices still win.
    environment+=("GUEST_CPU=host" "TARBOOT_X64_ACCEL=kvm")
fi
script=
if [[ $mode == soc ]]; then
    script=$tree/tarboot/soc/qemu/slots.sh
else
    command -v virt-fw-vars >/dev/null && command -v sbsign >/dev/null && command -v mformat >/dev/null \
        || { echo "slot-scenarios.sh: the Secure Boot scenarios need virt-fw-vars, sbsign and mtools on PATH" >&2; exit 2; }
    if [[ $arch == aarch64 ]]; then
        code=${SECURE_FIRMWARE_AARCH64:-}
        [[ -f $code ]] || { echo "slot-scenarios.sh: the UEFI scenarios need SECURE_FIRMWARE_AARCH64, an EDK II code image for aarch64 virt built with Secure Boot" >&2; exit 2; }
        vars_name=edk2-arm-vars.fd
        vars_template=$(bash "$here/qemu-firmware.sh" "$qemu" "$vars_name") \
            || { echo "slot-scenarios.sh: no $vars_name for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        vars_file=$vars_template/$vars_name
    elif [[ $arch == x64 ]]; then
        vars_name=edk2-i386-vars.fd
        secure_firmware=$(bash "$here/qemu-firmware.sh" "$qemu" edk2-x86_64-secure-code.fd) \
            || { echo "slot-scenarios.sh: no edk2-x86_64-secure-code.fd for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        code=$secure_firmware/edk2-x86_64-secure-code.fd
        vars_template=$(bash "$here/qemu-firmware.sh" "$qemu" "$vars_name") \
            || { echo "slot-scenarios.sh: no $vars_name for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
        vars_file=$vars_template/$vars_name
    else
        # QEMU's stock RISC-V EDK II is not a Secure Boot build; the operator
        # names such a firmware build and its variable-store template.
        code=${SECURE_FIRMWARE_RV64:-}
        vars_file=${SECURE_FIRMWARE_RV64_VARS:-}
        [[ -f $code && -f $vars_file ]] || { echo "slot-scenarios.sh: the rv64 UEFI scenarios need SECURE_FIRMWARE_RV64 and SECURE_FIRMWARE_RV64_VARS" >&2; exit 2; }
    fi
    bash "$here/secure-boot-store.sh" "$output/secure-boot" "$vars_file"
    environment+=(
        "EDK2_CODE=$code"
        "EDK2_VARS=$output/secure-boot/secure-vars.fd"
        "SECURE_BOOT_KEY=$output/secure-boot/secure-boot.key"
        "SECURE_BOOT_CERT=$output/secure-boot/secure-boot.pem"
    )
    script=$tree/tarboot/uefi/qemu/slots.sh
fi

# Read the protected slot state of a machine after its run, through the
# owner harness's offline TPM commands.
tpm_state() (
    here=$tree/tarboot/soc/qemu
    . "$here/tpm.sh"
    tpm_offline "$1" state
)

# Check what the wrong-slot scenario must leave behind: slot A's three tries
# spent on the set signed for B, the fallback into the valid B set, and the
# protected state of section 6.5. `pattern` is the refusal line the chain
# prints for one try (the raw payload names the mismatch; the UEFI
# application returns one generic refusal to firmware).
wrong_slot_held() {  # <console> <TPM work directory> <one try's refusal pattern>
    local console=$1 tpm=$2 pattern=$3 refusals fallbacks state
    refusals=$(grep -c "$pattern" "$console" || true)
    ((refusals == 3)) || {
        echo "slot-scenarios.sh: slot binding: expected 3 wrong-slot refusals, saw $refusals" >&2
        return 1
    }
    fallbacks=$(grep -c 'TARWIN-B0003' "$console" || true)
    ((fallbacks == 1)) || {
        echo "slot-scenarios.sh: slot binding: expected one exhausted-slot fallback, saw $fallbacks" >&2
        return 1
    }
    grep -q '^BOOT-TEST PASS' "$console" \
        || { echo "slot-scenarios.sh: slot binding: the fallback kernel did not pass" >&2; return 1; }
    grep -q '^  slot=B' "$console" \
        || { echo "slot-scenarios.sh: slot binding: the kernel was not entered from slot B" >&2; return 1; }
    state=$(tpm_state "$tpm")
    [[ $state == 'active=B a=0- b=2- recovery=0 floor=1' ]] || {
        echo "slot-scenarios.sh: slot binding: protected state is not the spent-A/fallback-B state: $state" >&2
        return 1
    }
}

mkdir -p "$output/run"
runharness env "${environment[@]}" "$script" "$output/run" "$seconds"

# Section 6.3 end to end: a boot set is valid only in the slot its signed
# configuration names. The owner scenarios leave their correctly signed B
# set behind; putting that very set in slot A is the mismatch (its signature
# and rollback version are valid), while the same set in slot B is the valid
# fallback. No new signing identity or image is involved.
echo "== boot set signed for another slot"
if [[ $mode == soc ]]; then
    wrong=$output/wrong-slot-soc
    rm -rf "$wrong"
    mkdir -p "$wrong"
    ln -s "$output/run/build" "$wrong/build"
    run env "${environment[@]}" TARBOOT_PREBUILT=1 \
        TARBOOT_SET_B="$output/run/set/B.TIR" TARBOOT_SIG_B="$output/run/set/B.SIG" \
        "$tree/tarboot/soc/qemu/run.sh" \
        "$output/run/set/B.TIR" "$output/run/set/B.SIG" "$(date +%s)" "$wrong" "$seconds" \
        >"$wrong/console"
    wrong_slot_held "$wrong/console" "$wrong" 'the boot set is signed for another slot'
else
    machine=$output/run/uefi
    console=$output/wrong-slot-uefi-console
    run env "${environment[@]}" TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=1 \
        "$tree/tarboot/uefi/qemu/run.sh" "$output/run/root.der" "$machine" \
        "BOOT-A.TIR=$output/run/set/B.TIR" "BOOT-A.SIG=$output/run/set/B.SIG" \
        "BOOT-B.TIR=$output/run/set/B.TIR" "BOOT-B.SIG=$output/run/set/B.SIG" \
        -- "$seconds" >"$console"
    # A slot mismatch has no section 35 code of its own; on this chain it is
    # the generic authenticated-set refusal. A signature or rollback code
    # here would mean the scenario measured another refusal.
    if grep -q 'TARWIN-B000[12]' "$console"; then
        echo "slot-scenarios.sh: slot binding: the wrong-slot set was refused as a bad signature or rollback" >&2
        exit 1
    fi
    wrong_slot_held "$console" "$machine" 'tarboot: the boot set was refused'
fi
echo "slot-scenarios.sh: section 6.3 slot binding held"
