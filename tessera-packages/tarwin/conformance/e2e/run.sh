#!/bin/bash
# End-to-end QEMU boot validation of the Tarwin boot chain (specification
# section 6): assemble a bootable EFI system partition, boot it under QEMU's
# UEFI firmware and report how far the chain got.
#
#   run.sh [--record] [--keep] [aarch64|x64|rv64]...
#
# With no architecture, all three run. For each architecture:
#
# - The signed W0 boot set is assembled from the tree's producers
#   (`assemble-boot-set.sh`) and installed as slot A.
# - Configuration `stock`: QEMU's stock firmware boots the guest image
#   (`build-guest.sh`), which runs tarboot's firmware interface and reports
#   each step. x64 also boots QEMU's Secure Boot capable firmware build with
#   no keys enrolled (configuration `secure-capable`).
# - Configuration `signed-w0`: the same boot set goes through tarboot's
#   kernel-entering diagnostic image (`tarboot/tests/FirmwareProbe`), which
#   authenticates it in the guest, enters the kernel and compares the
#   kernel's self-test result on the display.
#
# Each boot's boundary is compared with `boundaries.tsv`; the script fails
# when a boot stops anywhere else than recorded (earlier or later), and
# `--record` rewrites the record instead. `--keep` leaves the work directory
# in place and prints its path.
#
# Needs on PATH: qemu-system-aarch64, qemu-system-x86_64, qemu-system-riscv64
# (8.1 or later, with their bundled EDK II firmware; `QEMU_FIRMWARE` names
# another firmware directory), swtpm, timeout, and what `build-guest.sh` and
# `assemble-boot-set.sh` need. Optional environment:
#   TARWIN_E2E_SECONDS  how long one guest-image boot may take (default 120)
#   TARWIN_E2E_TOOLS    a directory that keeps the host tool builds between runs
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/toolchain.sh"

record=()
keep=0
architectures=()
for argument in "$@"; do
    case "$argument" in
        --record) record=(--record);;
        --keep) keep=1;;
        aarch64|x64|rv64) architectures+=("$argument");;
        *) echo "run.sh: unknown argument $argument" >&2; exit 2;;
    esac
done
[[ ${#architectures[@]} -gt 0 ]] || architectures=(aarch64 x64 rv64)

work=$(mktemp -d "${TMPDIR:-/tmp}/tarwin-e2e.XXXXXX")
cleanup() { if [[ $keep == 1 ]]; then echo "work directory: $work"; else rm -rf "$work"; fi; }
trap cleanup EXIT

tools=${TARWIN_E2E_TOOLS:-$work/tools}
mkdir -p "$tools"

# The firmware directory holding <file>: the one named, or one QEMU searches.
firmware_directory() {
    local qemu=$1 file=$2 directory
    if [[ -n ${QEMU_FIRMWARE:-} ]]; then
        [[ -f $QEMU_FIRMWARE/$file ]] && { echo "$QEMU_FIRMWARE"; return 0; }
        return 1
    fi
    while IFS= read -r directory; do
        [[ -f $directory/$file ]] && { echo "$directory"; return 0; }
    done < <("$qemu" -L help)
    return 1
}

echo "building the evaluator"
run swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" \
    --product tarwin-boot-e2e >"$work/host-build.log" 2>&1 \
    || { cat "$work/host-build.log" >&2; exit 2; }
evaluator=$(run swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" --show-bin-path)/tarwin-boot-e2e

# boot <architecture> <configuration> <firmware code file> <firmware variables file> <machine arguments>...
boot() {
    local arch=$1 configuration=$2 code=$3 vars=$4
    shift 4
    local qemu code_path vars_path directory code_status
    qemu=$(command -v "qemu-system-$system") \
        || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
    code_path=$(firmware_directory "$qemu" "$code")/$code \
        && vars_path=$(firmware_directory "$qemu" "$vars")/$vars \
        || { echo "run.sh: no $code and $vars for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }

    directory=$work/$arch-$configuration
    mkdir -p "$directory/esp/EFI/BOOT" "$directory/esp/EFI/TARWIN"
    if [[ ! -d $work/$arch-guest ]]; then
        echo "$arch: building the guest image"
        "$here/build-guest.sh" "$arch" "$work/$arch-guest" >"$work/$arch-guest.log" 2>&1 \
            || { cat "$work/$arch-guest.log" >&2; exit 2; }
    fi
    cp "$work/$arch-guest"/BOOT*.EFI "$directory/esp/EFI/BOOT/"
    # Slot A's boot-set object and detached signature, where tarboot reads them.
    if [[ -f $work/$arch-boot-set/BOOT.TIR ]]; then
        cp "$work/$arch-boot-set/BOOT.TIR" "$directory/esp/EFI/TARWIN/BOOT-A.TIR"
        cp "$work/$arch-boot-set/BOOT.SIG" "$directory/esp/EFI/TARWIN/BOOT-A.SIG"
    fi
    cp "$vars_path" "$directory/vars.fd"
    chmod u+w "$directory/vars.fd"

    echo "$arch $configuration: booting under $("$qemu" --version | head -n 1)"
    : >"$directory/console.log"
    code_status=0
    run timeout "${TARWIN_E2E_SECONDS:-120}" "$qemu" "$@" \
        -m 512 -smp 1 -display none -monitor none -nic none -no-reboot \
        -serial "file:$directory/console.log" \
        -object rng-random,filename=/dev/urandom,id=entropy -device virtio-rng-pci,rng=entropy \
        -drive "if=pflash,format=raw,readonly=on,file=$code_path" \
        -drive "if=pflash,format=raw,file=$directory/vars.fd" \
        -drive "if=none,id=esp,format=raw,readonly=on,file=fat:$directory/esp" \
        -device virtio-blk-pci,drive=esp \
        >"$directory/qemu.log" 2>&1 || code_status=$?
    # A boot that had to be stopped is reported as such; the capture still
    # says how far it got.
    [[ $code_status == 0 ]] || echo "$arch $configuration: QEMU ended with status $code_status (124 is the time limit)"

    "$evaluator" evaluate "$arch" "$configuration" "$directory/console.log" "$here/boundaries.tsv" \
        ${record[@]+"${record[@]}"} || status=1
}

# Assemble the architecture's signed boot set; false when the tree has no
# kernel image producer for it. Any other failure stops the run.
boot_set() {
    local arch=$1 code=0
    echo "$arch: assembling the signed boot set"
    "$here/assemble-boot-set.sh" "$arch" "$work/$arch-boot-set" "$tools" \
        >"$work/$arch-boot-set.log" 2>&1 || code=$?
    [[ $code == 0 ]] && return 0
    [[ $code == 3 ]] && { echo "$arch: no kernel image producer"; return 1; }
    cat "$work/$arch-boot-set.log" >&2
    exit 2
}

kernel_entry() {  # <architecture> <outcome>
    "$evaluator" kernel-entry "$1" signed-w0 "$2" "$here/boundaries.tsv" \
        ${record[@]+"${record[@]}"} || status=1
}

# Boot the signed set through tarboot's kernel-entering diagnostic image. Its
# runner provisions the TPM counter, boots QEMU and compares the kernel's
# self-test result on the display; this only tells a build failure from a
# failed boot by whether the image was produced.
signed_w0() {
    local arch=$1 set=$work/$1-boot-set scratch=$work/$1-signed-w0 qemu firmware code=0
    qemu=$(command -v qemu-system-aarch64) \
        || { echo "run.sh: no qemu-system-aarch64 on PATH" >&2; exit 2; }
    firmware=$(firmware_directory "$qemu" edk2-aarch64-code.fd) \
        || { echo "run.sh: no edk2-aarch64-code.fd for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
    mkdir -p "$scratch"
    echo "$arch signed-w0: building and booting tarboot's kernel-entering image"
    TMPDIR=$scratch EMBEDDED_SWIFTC=$swiftc QEMU_FIRMWARE=$firmware TARBOOT_PROBE_KEEP_SCRATCH=1 \
        TARBOOT_QEMU_ENROLLMENT=$set/enrollment.pub TARBOOT_TEST_SIGNATURE=$set/BOOT.SIG \
        TARBOOT_TEST_STAGE0_ARCHIVE=$set/BOOT.TIR TARBOOT_TEST_CPU=1 TARBOOT_TEST_FLOOR=1 \
        TARBOOT_TEST_TPM=1 TARBOOT_ENTER_W0=1 TARBOOT_TEST_DISPLAY=1 TARBOOT_TEST_RNG=1 \
        run bash "$here/../../tarboot/tests/FirmwareProbe/run.sh" aarch64 \
        >"$work/$arch-signed-w0.log" 2>&1 || code=$?
    if [[ $code == 0 ]]; then
        kernel_entry "$arch" self-test-passed
        return
    fi
    # The reason is the owner's log; show where it ends.
    grep -v '^$' "$work/$arch-signed-w0.log" | tail -n 6
    if compgen -G "$scratch/*/aarch64/esp/EFI/BOOT/BOOTAA64.EFI" >/dev/null; then
        kernel_entry "$arch" self-test-unconfirmed
    else
        kernel_entry "$arch" boot-image-unbuildable
    fi
}

status=0
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64) system=aarch64
            boot_set aarch64
            boot aarch64 stock edk2-aarch64-code.fd edk2-arm-vars.fd \
                -machine virt,gic-version=3 -cpu cortex-a72 -device ramfb
            signed_w0 aarch64;;
        x64) system=x86_64
            boot_set x64
            boot x64 stock edk2-x86_64-code.fd edk2-i386-vars.fd -machine q35 -vga std
            boot x64 secure-capable edk2-x86_64-secure-code.fd edk2-i386-vars.fd \
                -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on -vga std
            # tarboot's kernel-entering image exists for aarch64 only.
            kernel_entry x64 no-entry-path;;
        rv64) system=riscv64
            if boot_set rv64; then kernel_entry rv64 no-entry-path
            else kernel_entry rv64 kernel-image-unbuildable; fi
            boot rv64 stock edk2-riscv-code.fd edk2-riscv-vars.fd -machine virt -device ramfb;;
    esac
done
exit $status
