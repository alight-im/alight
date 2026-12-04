#!/bin/bash
# Run tarboot's own section 6.2/6.6 handoff scenarios from the end-to-end
# tree: two kernel entries at different randomized placements, the security
# state and developer-mode measurement, the panic-record handoff across a
# reset, firmware's framebuffer description and the standard-installation
# bit. The rv64 raw-payload chain also enters one kernel with landing pads
# and shadow stacks already in force.
#
#   handoff-scenarios.sh <soc|uefi> <aarch64|rv64> <output directory> [<seconds per boot>]
#
# `soc` is tarboot's raw payload chain (aarch64 and rv64). `uefi` is the
# application chain under EDK II with Secure Boot enforcing; tarboot's
# platform stand-in exists for aarch64 only, so that is the one UEFI
# combination this harness starts. The output directory keeps the owner
# suite's machines, consoles and boot artifacts; its disposable signing
# identity is destroyed as the owner suite intends.
#
# Exit status is the owner suite's: 0 only when every scenario held, 1 when
# one did not, 2 when the tools or firmware the machine needs are absent, 3
# for a chain the tree does not implement.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
usage="usage: handoff-scenarios.sh <soc|uefi> <aarch64|rv64> <output directory> [<seconds per boot>]"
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
        if [[ $mode == soc ]]; then
            echo "handoff-scenarios.sh: section 6.2's SoC chain is aarch64 and rv64; x64 is the UEFI chain" >&2
        else
            echo "handoff-scenarios.sh: tarboot's boot-path test kernel has no x64 entry, so the x64 UEFI handoff scenarios cannot be built" >&2
        fi
        exit 3;;
    *) echo "$usage" >&2; exit 2;;
esac
if [[ $mode == uefi && $arch != aarch64 ]]; then
    echo "handoff-scenarios.sh: tarboot's platform stand-in exists for aarch64 only" >&2
    exit 3
fi
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
. "$here/toolchain.sh"

qemu=${QEMU:-qemu-system-$system}
command -v "$qemu" >/dev/null \
    || { echo "handoff-scenarios.sh: no $qemu on PATH" >&2; exit 2; }
if [[ $mode == soc ]]; then
    require_tarboot_soc_qemu "$qemu" "$arch"
else
    require_qemu "$qemu"
fi
command -v python3 >/dev/null \
    || { echo "handoff-scenarios.sh: no python3 on PATH" >&2; exit 2; }
command -v swtpm >/dev/null \
    || { echo "handoff-scenarios.sh: no swtpm on PATH" >&2; exit 2; }
command -v "${OPENSSL:-openssl}" >/dev/null \
    || { echo "handoff-scenarios.sh: no ${OPENSSL:-openssl} on PATH" >&2; exit 2; }

# These scenarios build and boot for long enough that a workspace sync or a
# remount underneath them would mix two trees. As in run.sh, execute the
# copy snapshot-tree.sh made; the copy's own script is the one that reads
# tarboot and its package dependencies. Their owner harness also builds the
# kernel-image tools, which are not one of tarboot's package dependencies.
snapshot_paths=(
    tessera-packages/tarwin/tarboot
    tessera-packages/tarwin/tarwin-image
)
snapshot_scenario_exec handoff-scenarios.sh "$output" "$mode" "$arch" "$output" "$seconds"

# tarboot's owner scripts start their build scripts and runners by path, and
# a Cairn workspace does not carry the executable bit. Run them from a copy
# that has it, beside links to the Tarwin packages their SwiftPM tools build
# against.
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
script=
if [[ $mode == soc ]]; then
    script=$tree/tarboot/soc/qemu/boot.sh
else
    command -v virt-fw-vars >/dev/null && command -v sbsign >/dev/null && command -v mformat >/dev/null \
        || { echo "handoff-scenarios.sh: the Secure Boot scenarios need virt-fw-vars, sbsign and mtools on PATH" >&2; exit 2; }
    code=${SECURE_FIRMWARE_AARCH64:-}
    [[ -f $code ]] || { echo "handoff-scenarios.sh: the UEFI scenarios need SECURE_FIRMWARE_AARCH64, an EDK II code image for aarch64 virt built with Secure Boot" >&2; exit 2; }
    vars_template=$(bash "$here/qemu-firmware.sh" "$qemu" edk2-arm-vars.fd) \
        || { echo "handoff-scenarios.sh: no edk2-arm-vars.fd for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
    bash "$here/secure-boot-store.sh" "$output/secure-boot" "$vars_template/edk2-arm-vars.fd"
    environment+=(
        "EDK2_CODE=$code"
        "EDK2_VARS=$output/secure-boot/secure-vars.fd"
        "SECURE_BOOT_KEY=$output/secure-boot/secure-boot.key"
        "SECURE_BOOT_CERT=$output/secure-boot/secure-boot.pem"
    )
    script=$tree/tarboot/uefi/qemu/boot.sh
fi

mkdir -p "$output/run"
run env "${environment[@]}" "$script" "$output/run" "$seconds"
echo "handoff-scenarios.sh: section 6.6 handoff scenarios held"
