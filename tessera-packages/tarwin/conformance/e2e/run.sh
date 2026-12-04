#!/bin/bash
# End-to-end QEMU boot validation of the Tarwin boot chain (specification
# section 6): assemble a bootable EFI system partition, boot it under QEMU's
# UEFI firmware and report how far the chain got.
#
#   run.sh [--record] [--keep] [--only=<configuration>[,<configuration>...]] [aarch64|x64|rv64]...
#
# With no architecture, all three run. `--only` may be repeated; without it
# every configuration runs. For each architecture:
#
# - The signed W0 boot set is assembled from the tree's producers
#   (`assemble-boot-set.sh`) and installed as slot A.
# - Configuration `stock`: QEMU's stock firmware boots the guest image
#   (`build-guest.sh`), which runs tarboot's firmware interface and reports
#   each step. x64 also boots QEMU's Secure Boot capable firmware build with
#   no keys enrolled (configuration `secure-capable`).
# - Configurations `staged-kernel`, `preempt-probe`, `panic-probe`,
#   `observe-probe`, `guard-probe` and `shootdown-probe`: the kernel the
#   tree composes (`compose-kernel.sh`) and its five conformance variants,
#   entered directly as tarboot hands a kernel over. `soc-chain`,
#   `tarboot-uefi` and `secure-uefi` boot the composed kernel through tarboot.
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
#   TARWIN_E2E_UEFI_SECONDS  how long a boot of tarboot's UEFI application may take (default 600)
#   TARWIN_E2E_TOOLS    a directory that keeps the host tool builds between runs
#                       (and the copy of the tree they are made from)
#   TARWIN_E2E_LIVE_TREE=1  build from the tree itself instead of a copy of it
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/toolchain.sh"

record=()
keep=0
architectures=()
only=()
configurations=(stock secure-capable signed-w0 staged-kernel preempt-probe panic-probe observe-probe guard-probe shootdown-probe soc-chain tarboot-uefi secure-uefi)
for argument in "$@"; do
    case "$argument" in
        --record) record=(--record);;
        --keep) keep=1;;
        --only=*)
            names=${argument#--only=}
            [[ -n $names ]] || { echo "run.sh: --only names no configuration" >&2; exit 2; }
            IFS=',' read -r -a named <<< "$names"
            for name in "${named[@]}"; do
                [[ " ${configurations[*]} " == *" $name "* ]] \
                    || { echo "run.sh: unknown configuration $name" >&2; exit 2; }
                only+=("$name")
            done;;
        aarch64|x64|rv64) architectures+=("$argument");;
        *) echo "run.sh: unknown argument $argument" >&2; exit 2;;
    esac
done
[[ ${#architectures[@]} -gt 0 ]] || architectures=(aarch64 x64 rv64)

applicable() {  # <configuration> <architecture>
    case "$1" in
        secure-capable) [[ $2 == x64 ]];;
        soc-chain) [[ $2 != x64 ]];;
        *) true;;
    esac
}
for name in "${only[@]}"; do
    applicable_anywhere=1
    for arch in "${architectures[@]}"; do
        if applicable "$name" "$arch"; then applicable_anywhere=0; break; fi
    done
    ((applicable_anywhere == 0)) || { echo "run.sh: $name does not exist on the selected architectures" >&2; exit 2; }
done

selected() {  # <configuration>
    [[ ${#only[@]} == 0 ]] && return 0
    local name
    for name in "${only[@]}"; do [[ $name == "$1" ]] && return 0; done
    return 1
}

any_chain_selected() {
    selected soc-chain || selected tarboot-uefi || selected secure-uefi
}

work=${TARWIN_E2E_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/tarwin-e2e.XXXXXX")}
cleanup() { if [[ $keep == 1 ]]; then echo "work directory: $work"; else rm -rf "$work"; fi; }
trap cleanup EXIT

tools=${TARWIN_E2E_TOOLS:-$work/tools}
mkdir -p "$tools"

# The run reads one state of the tree, from a copy on a local file system
# (`snapshot-tree.sh`). A tree on a file system that is taken away and
# mounted again under a run (a Cairn workspace whose daemon restarts), or
# that a sync changes, fails or mixes whatever reads it at that moment, and
# neither says anything about the tree. From here on `here` is the copy; the
# record is the copy's until the run ends, when `--record` puts it back.
# The shell reads a script as it runs it, so the run goes on as the copy's
# own `run.sh`: nothing of it is read from the tree after the copy is taken.
# `TARWIN_E2E_LIVE_TREE=1` runs on the tree itself.
origin=${TARWIN_E2E_ORIGIN:-$here}
if [[ ${TARWIN_E2E_LIVE_TREE:-0} != 1 && -z ${TARWIN_E2E_ORIGIN:-} ]]; then
    echo "copying the tree the run builds from"
    copy=$(bash "$here/snapshot-tree.sh" "$tools/tree") || exit 2
    trap - EXIT
    TARWIN_E2E_ORIGIN=$here TARWIN_E2E_WORK=$work exec bash "$copy/run.sh" "$@"
fi
cd "$here"
ledger=$here/boundaries.tsv
# Which number the kernel publishes for which stage is the kernel's to say:
# the evaluator reads it from the declaration the kernel is composed from.
export TARWIN_KERNEL_STAGES=$here/../../../tessera/build/tarwin-kernel/Sources/TarwinKernel/BootRecord.swift
tree_held() {
    ls . >/dev/null 2>&1 && [[ -r $ledger ]] && return 0
    echo "run.sh: the source tree went away during the run; nothing it produced or failed to produce since is a verdict" >&2
    exit 2
}
# Every verdict is given here, and only on a tree that was there throughout.
verdict() { tree_held; "$evaluator" "$@" || status=1; }
# Put the record the run wrote back in the tree it was copied from. When
# that tree is away at this moment the record stays in the work directory.
return_record() {
    [[ ${#record[@]} -gt 0 && $here != "$origin" ]] || return 0
    cmp -s "$ledger" "$origin/boundaries.tsv" 2>/dev/null && return 0
    if cp "$ledger" "$origin/boundaries.tsv" 2>/dev/null; then return 0; fi
    cp "$ledger" "$work/boundaries.tsv"
    keep=1
    echo "run.sh: the tree is away; the record is $work/boundaries.tsv, to be copied to $origin/boundaries.tsv" >&2
    exit 2
}

# The firmware directory holding <file>: the one named, or one QEMU searches.
firmware_directory() {
    bash "$here/qemu-firmware.sh" "$1" "$2"
}

echo "building the evaluator"
run swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" \
    --product tarwin-boot-e2e >"$work/host-build.log" 2>&1 \
    || { cat "$work/host-build.log" >&2; exit 2; }
evaluator=$(run swift build -j 2 -c release --package-path "$here" --scratch-path "$tools/evaluator" --show-bin-path)/tarwin-boot-e2e

# Every boot the run is about to make must already have a boundary unless
# this is the run that records it. Finding a missing one after the builds
# and boots costs the whole run; finding it here costs nothing.
if [[ ${#record[@]} == 0 ]]; then
    expected=()
    for arch in "${architectures[@]}"; do
        for configuration in "${configurations[@]}"; do
            if applicable "$configuration" "$arch" && selected "$configuration"; then
                expected+=("$arch:$configuration")
            fi
        done
    done
    "$evaluator" ledger-check "$ledger" "${expected[@]}" || exit 1
fi

# boot <architecture> <configuration> <firmware code file> <firmware variables file> <machine arguments>...
boot() {
    local arch=$1 configuration=$2 code=$3 vars=$4
    shift 4
    local qemu code_path vars_path directory code_status
    qemu=$(command -v "qemu-system-$system") \
        || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
    require_qemu "$qemu"
    code_path=$(firmware_directory "$qemu" "$code")/$code \
        && vars_path=$(firmware_directory "$qemu" "$vars")/$vars \
        || { echo "run.sh: no $code and $vars for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }

    directory=$work/$arch-$configuration
    mkdir -p "$directory/esp/EFI/BOOT" "$directory/esp/EFI/TARWIN"
    if [[ ! -d $work/$arch-guest ]]; then
        echo "$arch: building the guest image"
        bash "$here/build-guest.sh" "$arch" "$work/$arch-guest" >"$work/$arch-guest.log" 2>&1 \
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

    verdict evaluate "$arch" "$configuration" "$directory/console.log" "$ledger" \
        ${record[@]+"${record[@]}"}
}

# Assemble the architecture's signed W0 boot set; false when the tree's
# producers cannot make it (none for the architecture, or one that fails,
# whose last errors are shown).
boot_set() {
    local arch=$1 code=0
    echo "$arch: assembling the signed boot set"
    bash "$here/assemble-boot-set.sh" "$arch" "$work/$arch-boot-set" "$tools" \
        >"$work/$arch-boot-set.log" 2>&1 || code=$?
    [[ $code == 0 ]] && return 0
    tree_held
    rm -rf "$work/$arch-boot-set"
    if [[ $code == 3 ]]; then
        echo "$arch: no kernel image producer"
    else
        echo "$arch: the kernel image producer failed"
        grep -a 'error' "$work/$arch-boot-set.log" | grep -av '^ *[0-9]* *|' | head -n 4 || true
    fi
    return 1
}

kernel_entry() {  # <architecture> <outcome>
    verdict kernel-entry "$1" signed-w0 "$2" "$ledger" \
        ${record[@]+"${record[@]}"}
}

# Boot the signed set through tarboot's kernel-entering diagnostic image. Its
# runner provisions the TPM counter, boots QEMU and compares the kernel's
# self-test result on the display; this only tells a build failure from a
# failed boot by whether the image was produced.
signed_w0() {
    local arch=$1 set=$work/$1-boot-set scratch=$work/$1-signed-w0 qemu firmware code=0
    qemu=$(command -v qemu-system-aarch64) \
        || { echo "run.sh: no qemu-system-aarch64 on PATH" >&2; exit 2; }
    require_qemu "$qemu"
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

# Compose the architecture's kernel image once; sets `composition` to
# complete, partial-kernel or kernel-unbuildable.
compose() {
    local arch=$1
    echo "$arch: composing the kernel image"
    composition=$(bash "$here/compose-kernel.sh" "$arch" "$tools/kernel" "$tools" 2>"$work/$arch-compose.log") \
        || { cat "$work/$arch-compose.log" >&2; exit 2; }
    if [[ $composition != complete ]]; then
        echo "$arch: kernel composition is $composition"
        if [[ $composition == partial-kernel ]]; then
            echo "$arch: left out, not compiling in the kernel profile:" \
                $(cat "$tools/kernel/tarwin-kernel-$arch.excluded")
        else
            grep -a 'build-kernel:\|^ld.lld: error\|rror:' "$tools/kernel/compose-$arch.log" \
                | grep -av '^ *[0-9]* *|' | tail -n 6 || true
        fi
    fi
}

# Build the staging tool the first direct kernel entry needs, once.
stager=
image_stager() {
    [[ -n $stager ]] && return 0
    run swift build -j 2 -c release --package-path "$here/../../tarwin-image" \
        --scratch-path "$tools/tarwin-image" --product tarwin-image-stage >"$work/stage-build.log" 2>&1 \
        || { cat "$work/stage-build.log" >&2; exit 2; }
    stager=$(run swift build -j 2 -c release --package-path "$here/../../tarwin-image" \
        --scratch-path "$tools/tarwin-image" --show-bin-path)/tarwin-image-stage
}

# Enter the composed kernel directly, staged as tarboot would hand it over,
# with the composition's own check; the stage the kernel published and the
# exceptions it took are that check's observations.
staged_kernel() {
    local arch=$1 line stage=none exceptions=0 qemu
    if [[ $composition == kernel-unbuildable ]]; then
        verdict staged-kernel "$arch" staged-kernel "$composition" none 0 \
            "$ledger" ${record[@]+"${record[@]}"}
        return
    fi
    image_stager
    qemu=$(command -v "qemu-system-$system") \
        || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
    require_qemu "$qemu"
    echo "$arch staged-kernel: entering the composed kernel under $("$qemu" --version | head -n 1)"
    PATH=$bin:$PATH TARWIN_IMAGE_STAGE=$stager BOOT_SECONDS=${TARWIN_E2E_KERNEL_SECONDS:-20} \
        run sh "$here/../../../tessera/build/tarwin-kernel/boot-check.sh" "$arch" "$tools/kernel" \
        >"$work/$arch-staged-kernel.log" 2>&1 || true
    line=$(grep -a '^stage word ' "$work/$arch-staged-kernel.log" | tail -n 1 || true)
    if [[ $line =~ =\ ([0-9a-f]+),.*\ exceptions\ ([0-9]+) ]]; then
        stage=${BASH_REMATCH[1]} exceptions=${BASH_REMATCH[2]}
    elif [[ $line =~ exceptions\ ([0-9]+) ]]; then
        exceptions=${BASH_REMATCH[1]}
    else
        cat "$work/$arch-staged-kernel.log" >&2
    fi
    verdict staged-kernel "$arch" staged-kernel "$composition" "$stage" "$exceptions" \
        "$ledger" ${record[@]+"${record[@]}"}
}

# Enter a conformance variant of the composed kernel the same way: the
# preemption probe (configuration `preempt-probe`: two threads that never
# yield, sections 12.9 and 17) or the fault probe (`panic-probe`: one kernel
# fault, the panic record, the reset through firmware and the boot after it,
# sections 30.1 and 28.4) or the observation probe (`observe-probe`: the
# preemption probe traced, one kernel fault, and the log and trace tails of
# the panic record read by the boot after it, sections 28.1, 28.2 and 28.4)
# or the guard probe (`guard-probe`: one write to the byte after a large
# allocation, which only a fault in its guard page turns into the panic
# record the boot after the reset finds, section 14.4) or the shootdown
# probe (`shootdown-probe`: memory of the heap's large range read on every
# processor through a remote call, freed, then read again, which only the
# withdrawal of its cached translations turns into the fault whose record
# the boot after the reset finds, section 18.3).
# The variant is the same kernel packages around another composition,
# composed here; the verdict on what the kernel published is the evaluator's.
kernel_probe() {  # <architecture> <preempt|panic|observe|guard|shootdown>
    local arch=$1 probe=$2 configuration=$2-probe variant=$2 mode=$2 built line stage=none previous=unreadable tails=unreadable exceptions=0 qemu
    [[ $probe == panic ]] && variant=probe
    echo "$arch $configuration: composing the kernel's $probe probe"
    built=$(bash "$here/compose-kernel.sh" "$arch" "$tools/kernel" "$tools" "$variant" 2>"$work/$arch-$configuration-compose.log") \
        || { cat "$work/$arch-$configuration-compose.log" >&2; exit 2; }
    if [[ $built == kernel-unbuildable ]]; then
        grep -a 'build-kernel:\|^ld.lld: error\|rror:' "$tools/kernel/compose-$arch-$variant.log" \
            | grep -av '^ *[0-9]* *|' | tail -n 6 || true
    else
        image_stager
        qemu=$(command -v "qemu-system-$system") \
            || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
        require_qemu "$qemu"
        echo "$arch $configuration: entering it under $("$qemu" --version | head -n 1)"
        PATH=$bin:$PATH TARWIN_IMAGE_STAGE=$stager BOOT_SECONDS=${TARWIN_E2E_KERNEL_SECONDS:-20} \
            run sh "$here/../../../tessera/build/tarwin-kernel/boot-check.sh" "$arch" "$tools/kernel" - "$mode" \
            >"$work/$arch-$configuration.log" 2>&1 || true
        line=$(grep -a '^stage word ' "$work/$arch-$configuration.log" | tail -n 1 || true)
        if [[ $line =~ exceptions\ ([0-9]+) ]]; then
            exceptions=${BASH_REMATCH[1]}
            [[ $line =~ =\ ([0-9a-f]+), ]] && stage=${BASH_REMATCH[1]}
            [[ $line =~ previous\ panic\ ([0-9a-f]+), ]] && previous=${BASH_REMATCH[1]}
            line=$(grep -a '^previous panic tails ' "$work/$arch-$configuration.log" | tail -n 1 || true)
            [[ $line =~ tails\ ([0-9a-f]+)$ ]] && tails=${BASH_REMATCH[1]}
        else
            cat "$work/$arch-$configuration.log" >&2
        fi
    fi
    verdict kernel-probe "$arch" "$configuration" "$built" "$probe" "$stage" "$previous" "$tails" "$exceptions" \
        "$ledger" ${record[@]+"${record[@]}"}
}

tarboot_result() {  # <architecture> <configuration> <build outcome> <console|-> <kernel stage> [--left-memory]
    verdict tarboot "${@:1:5}" "$ledger" ${record[@]+"${record[@]}"} "${@:6}"
}

# Wait for a tarboot image started by its owner's runner (process <runner>,
# console <console>, monitor <monitor>) to finish with the console, then read
# the stage the kernel published and end the machine. Sets `machine`
# (`absent` when the runner ended without starting one), `stage` and
# `observation` (arguments for the evaluation).
observe_tarboot() {  # <runner> <console> <monitor> <scratch> <ram base> <ram bytes> <seconds the runner allows>
    local runner=$1 console=$2 monitor=$3 scratch=$4 base=$5 bytes=$6 limit=$7 state=running attempt quiet=0 waited=0 counter published
    stage=none
    observation=()
    machine=absent
    while kill -0 "$runner" 2>/dev/null; do
        sleep 2
        [[ -S $monitor && -f $console ]] || continue
        machine=started
        state=$("$evaluator" tarboot-state "$console")
        waited=$((waited + 2))
        if [[ $state == admitted ]]; then
            # The UEFI application has no console once it has exited boot
            # services. A boot processor above memory is in the kernel at its
            # virtual base (the shell reads the upper half as negative); one
            # still in memory late in the boot may be a kernel that stopped
            # at its physical stage.
            if counter=$("$evaluator" counter "$monitor") && ((counter < 0 || counter >= base + bytes)) \
                || ((waited >= limit * 3 / 4)); then
                state=entered
                break
            fi
            continue
        fi
        [[ $state == running ]] || break
        # An image that has said nothing for a while may have trapped before
        # it had a console: then its processor is no longer in memory.
        [[ -s $console ]] && continue
        quiet=$((quiet + 2))
        if ((quiet >= 20)) && counter=$("$evaluator" counter "$monitor") \
            && ((counter < base || counter >= base + bytes)); then
            echo "  no console output; the boot processor is at $counter, outside memory"
            observation=(--left-memory)
            break
        fi
    done
    [[ -f $console ]] && machine=started
    if [[ $state == installed || $state == entered ]]; then
        # The kernel's bootstrap takes well under a second of machine time.
        for ((attempt = 0; attempt < ${TARWIN_E2E_KERNEL_SECONDS:-20} / 2; attempt++)); do
            sleep 2
            published=$("$evaluator" kernel-stage "$monitor" "$scratch" "$base" "$bytes") || break
            stage=$(sed -n 's/^stage //p' <<<"$published")
            # A kernel that has done all its composition does publishes nothing further.
            grep -qx settled <<<"$published" && break
        done
        [[ -n $stage ]] || stage=none
    fi
    # End the machine rather than wait out the runner's time limit.
    [[ -S $monitor ]] && "$evaluator" end-machine "$monitor" || true
    wait "$runner" 2>/dev/null || true
}

# A runner that ended without starting its machine booted nothing: no verdict.
machine_ran() {  # <runner log>
    [[ $machine == started ]] && return 0
    grep -av '^$' "$1" | tail -n 6 >&2
    echo "run.sh: tarboot's runner ended without starting the machine" >&2
    exit 2
}

# The complete signed boot set around the composed kernel; false when it
# cannot be made (the evaluation is recorded here).
kernel_boot_set() {  # <architecture> <configuration>...
    local arch=$1 configuration
    shift
    [[ -f $work/$arch-kernel-set/BOOT.SIG ]] && return 0
    if [[ $composition != kernel-unbuildable ]]; then
        echo "$arch: assembling the complete boot set around the composed kernel"
        local code=0
        bash "$here/assemble-kernel-boot-set.sh" "$arch" "$tools/kernel/tarwin-kernel-$arch.img" \
            "$work/$arch-kernel-set" "$tools" >"$work/$arch-kernel-set.log" 2>&1 || code=$?
        ((code == 0)) && return 0
        grep -av '^$' "$work/$arch-kernel-set.log" | tail -n 6
        ((code == 2)) && { echo "run.sh: the boot set's producers could not be run" >&2; exit 2; }
    fi
    for configuration in "$@"; do
        tarboot_result "$arch" "$configuration" \
            "$([[ $composition == kernel-unbuildable ]] && echo kernel-unbuildable || echo boot-set-unbuildable)" - none
    done
    return 1
}

# Boot the complete boot set through tarboot's raw payload, the SoC boot
# chain of section 6.2, with tarboot's own runner playing the chain.
soc_chain() {
    local arch=$1 directory=$work/$1-soc-chain set=$work/$1-kernel-set qemu base
    # The runner's machine: `virt` with 8 GiB of memory, at 1 GiB on aarch64
    # (entered at EL2) and at 2 GiB on rv64 (entered in HS-mode by OpenSBI).
    case "$arch" in
        aarch64) base=0x40000000;;
        rv64) base=0x80000000;;
    esac
    qemu=$(command -v "qemu-system-$system") \
        || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
    require_qemu "$qemu"
    mkdir -p "$directory"
    echo "$arch soc-chain: building tarboot's raw payload"
    if ! PATH=$bin:$PATH EMBEDDED_SWIFTC=$swiftc run sh "$here/../../tarboot/soc/build.sh" "$arch" \
        "$directory/build" >"$directory/build.log" 2>&1; then
        grep -av '^$' "$directory/build.log" | tail -n 6
        tarboot_result "$arch" soc-chain boot-image-unbuildable - none
        return
    fi
    echo "$arch soc-chain: booting under $("$qemu" --version | head -n 1)"
    QEMU=$here/observed-qemu.sh TARWIN_E2E_QEMU=$qemu TARWIN_E2E_MONITOR=$directory/monitor \
        TARBOOT_ARCH=$arch TARBOOT_PREBUILT=1 run sh "$here/../../tarboot/soc/qemu/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
        "$(date +%s)" "$directory" "${TARWIN_E2E_SECONDS:-120}" >"$directory/runner.log" 2>&1 &
    observe_tarboot $! "$directory/console" "$directory/monitor" "$directory/memory" "$base" 0x200000000 \
        "${TARWIN_E2E_SECONDS:-120}"
    machine_ran "$directory/runner.log"
    tarboot_result "$arch" soc-chain "$composition" "$directory/console" "$stage" \
        ${observation[@]+"${observation[@]}"}
}

# The certificate and key of a fresh disposable Secure Boot identity, and
# QEMU's variable store with that identity as platform key, key exchange key
# and the one signer firmware accepts, Secure Boot enforcing.
secure_boot_store() {  # <directory> <variable store template>
    bash "$here/secure-boot-store.sh" "$1" "$2"
}

# Boot the complete boot set through tarboot's UEFI application under EDK II,
# with tarboot's own runner (an NVMe disk and a TPM holding Tarwin's indices).
# Configuration `tarboot-uefi` is QEMU's stock firmware starting the
# application. Configuration `secure-uefi` is firmware that enforces Secure
# Boot under a fresh disposable identity, with the images signed for it. On
# aarch64 (the image in SECURE_FIRMWARE_AARCH64) firmware starts tarboot's
# platform stand-in, which reports the firmware versions section 5.2 asks for
# and has firmware load the application. On x64 the harness compiles the same
# stand-in, unmodified, and admits it in its executable copy of tarboot's
# runner; tarboot itself offers it for aarch64 only because no CPU QEMU
# emulates passes section 5.1, while this chain can use the host processor.
# On rv64 there is no stand-in, and QEMU ships no EDK II with Secure Boot for its
# RISC-V `virt`: SECURE_FIRMWARE_RV64 names one (its variable store template
# in SECURE_FIRMWARE_RV64_VARS), and without it the chain is not started.
tarboot_uefi() {  # <architecture> <configuration>
    local arch=$1 configuration=$2 directory=$work/$1-$2 set=$work/$1-kernel-set qemu firmware package
    # Firmware's own start and its reads of the boot set take most of a boot
    # here; the machine is ended as soon as the boot's outcome is known.
    local code vars base bytes seconds=${TARWIN_E2E_UEFI_SECONDS:-600}
    local -a secure=() acceleration=()
    # The same processor choice as the direct x64 kernel entries (below):
    # where this machine is x64 and offers KVM, the chain runs on its host
    # processor instead of a QEMU-invented one that cannot meet section 5.1.
    # GUEST_CPU and TARWIN_E2E_ACCEL stay the operator's override.
    if [[ $arch == x64 && ${x64_kvm:-0} == 1 && -z ${GUEST_CPU:-} && -z ${TARWIN_E2E_ACCEL:-} ]]; then
        acceleration=("GUEST_CPU=host" "TARWIN_E2E_ACCEL=kvm")
    fi
    # The runner's machine: `virt` with 16 GiB of memory at 1 GiB, or `q35`
    # with 16 GiB below and above its 32-bit hole, which ends at 4 GiB.
    case "$arch" in
        aarch64) code=edk2-aarch64-code.fd vars=edk2-arm-vars.fd base=0x40000000 bytes=0x400000000;;
        x64)
            code=edk2-x86_64-code.fd
            # The stock-firmware control and the Secure Boot chain are
            # different firmware builds.
            if [[ $configuration == secure-uefi ]]; then code=edk2-x86_64-secure-code.fd; fi
            vars=edk2-i386-vars.fd base=0 bytes=0x500000000;;
        # `virt` with 16 GiB of memory at 2 GiB, entered in HS-mode by OpenSBI.
        rv64) code=edk2-riscv-code.fd vars=edk2-riscv-vars.fd base=0x80000000 bytes=0x400000000;;
    esac
    if [[ $arch == rv64 && $configuration == secure-uefi && ! -f ${SECURE_FIRMWARE_RV64:-} ]]; then
        echo "$arch $configuration: no EDK II with Secure Boot for the RISC-V machine (SECURE_FIRMWARE_RV64)"
        tarboot_result "$arch" "$configuration" no-secure-firmware - none
        return
    fi
    qemu=$(command -v "qemu-system-$system") \
        || { echo "run.sh: no qemu-system-$system on PATH" >&2; exit 2; }
    require_qemu "$qemu"
    firmware=$(firmware_directory "$qemu" "$code") \
        || { echo "run.sh: no $code for $qemu; set QEMU_FIRMWARE" >&2; exit 2; }
    code=$firmware/$code vars=$firmware/$vars
    mkdir -p "$directory/esp"
    if [[ $configuration == secure-uefi ]]; then
        secure=("SECURE_BOOT_KEY=$directory/secure-boot.key" "SECURE_BOOT_CERT=$directory/secure-boot.pem")
        if [[ $arch == aarch64 ]]; then
            code=${SECURE_FIRMWARE_AARCH64:-}
            [[ -f $code ]] || { echo "run.sh: secure-uefi needs SECURE_FIRMWARE_AARCH64, an EDK II code image for aarch64 virt built with Secure Boot" >&2; exit 2; }
            secure+=(TARBOOT_PLATFORM_STANDIN=1)
        elif [[ $arch == rv64 ]]; then
            code=$SECURE_FIRMWARE_RV64
            [[ -f ${SECURE_FIRMWARE_RV64_VARS:-} ]] || { echo "run.sh: secure-uefi on rv64 needs SECURE_FIRMWARE_RV64_VARS, the variable store template of SECURE_FIRMWARE_RV64" >&2; exit 2; }
            vars=$SECURE_FIRMWARE_RV64_VARS
        fi
        secure_boot_store "$directory" "$vars"
        vars=$directory/secure-vars.fd
    fi
    cp "$set/BOOT.TIR" "$directory/esp/BOOT-A.TIR"
    cp "$set/BOOT.SIG" "$directory/esp/BOOT-A.SIG"
    # The release root the application enforces is the set's signer.
    python3 "$here/../../tarboot/soc/qemu/soc_chain.py" root "$set/BOOT.SIG" "$directory/root.der"
    # tarboot's runner starts its build scripts by path, and a Cairn workspace
    # does not carry the executable bit: run it from a copy of tarboot that
    # has it, beside links to the packages it builds against.
    mkdir -p "$directory/tree"
    for package in "$here"/../../*/; do
        package=$(CDPATH= cd -- "$package" && pwd)
        [[ ${package##*/} == tarboot ]] || ln -s "$package" "$directory/tree/${package##*/}"
    done
    mkdir "$directory/tree/tarboot"
    cp -R "$here/../../tarboot/Sources" "$here/../../tarboot/uefi" "$here/../../tarboot/soc" \
        "$directory/tree/tarboot/"
    find "$directory/tree/tarboot" -name '*.sh' -exec chmod +x {} +
    if [[ $arch == x64 && $configuration == secure-uefi ]]; then
        # tarboot offers its QEMU platform stand-in for aarch64 only, since
        # its emulated x64 processors never pass section 5.1. The end-to-end
        # chain can run on the host processor through KVM, where one may. Add
        # the x64 target to the copy of its own build script and admit that
        # target in the copy of the runner. Both replacements are exact, so a
        # changed owner script stops the harness rather than being patched in
        # the wrong place; the stand-in source and compile line remain its own.
        python3 - "$directory/tree/tarboot/uefi/qemu/run.sh" \
            "$directory/tree/tarboot/uefi/qemu/platform/build.sh" <<'PY'
from pathlib import Path
import sys

def replace_once(path, old, new, description):
    text = path.read_text()
    if old not in text:
        sys.exit("tarboot's " + description + " no longer has the gate this harness extends")
    path.write_text(text.replace(old, new, 1))

replace_once(
    Path(sys.argv[1]),
    '''if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ] && [ "$arch" != aarch64 ]; then
  echo "run.sh: the platform stand-in exists for aarch64 only" >&2
  exit 2
fi
''',
    '''if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ] && [ "$arch" != aarch64 ] && [ "$arch" != x64 ]; then
  echo "run.sh: the platform stand-in exists for aarch64 only" >&2
  exit 2
fi
''',
    "UEFI runner")
replace_once(
    Path(sys.argv[2]),
    '''case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
''',
    '''case $arch in
  aarch64) triple=aarch64-none-none-elf; pe=aarch64-unknown-windows-msvc ;;
  x64) triple=x86_64-unknown-none-elf; pe=x86_64-unknown-windows-msvc ;;
  *) echo "build.sh: no platform stand-in for $arch" >&2; exit 2 ;;
esac
''',
    "platform stand-in build script")
PY
        secure+=(TARBOOT_PLATFORM_STANDIN=1)
    fi
    echo "$arch $configuration: building and booting tarboot's UEFI application"
    run env PATH="$bin:$PATH" TARBOOT_ARCH="$arch" EMBEDDED_SWIFTC="$swiftc" \
        QEMU="$here/observed-qemu.sh" TARWIN_E2E_QEMU="$qemu" \
        TARWIN_E2E_MONITOR="$directory/monitor" EDK2_CODE="$code" EDK2_VARS="$vars" \
        ${secure[@]+"${secure[@]}"} ${acceleration[@]+"${acceleration[@]}"} \
        sh "$directory/tree/tarboot/uefi/qemu/run.sh" "$directory/root.der" "$directory" \
        "$directory/esp/BOOT-A.TIR" "$directory/esp/BOOT-A.SIG" -- "$seconds" \
        >"$directory/runner.log" 2>&1 &
    observe_tarboot $! "$directory/console" "$directory/monitor" "$directory/memory" "$base" "$bytes" \
        "$seconds"
    if [[ ! -f $directory/build/tarboot.efi ]]; then
        grep -av '^$' "$directory/runner.log" | tail -n 6
        tarboot_result "$arch" "$configuration" boot-image-unbuildable - none
        return
    fi
    machine_ran "$directory/runner.log"
    tarboot_result "$arch" "$configuration" "$composition" "$directory/console" "$stage" \
        ${observation[@]+"${observation[@]}"}
}

run_probes() {  # <architecture>
    local arch=$1 probe
    for probe in preempt panic observe guard shootdown; do
        if selected "$probe-probe"; then kernel_probe "$arch" "$probe"; fi
    done
}

signed_w0_result() {  # <architecture>
    local arch=$1
    if [[ ! -d $work/$arch-boot-set ]]; then
        kernel_entry "$arch" kernel-image-unbuildable
    elif [[ $arch == aarch64 ]]; then
        signed_w0 "$arch"
    else
        # tarboot's kernel-entering image exists for aarch64 only.
        kernel_entry "$arch" no-entry-path
    fi
}

run_tarboot_chains() {  # <architecture>
    local arch=$1 configuration
    local configurations=()
    if [[ $arch != x64 ]] && selected soc-chain; then configurations+=(soc-chain); fi
    if selected tarboot-uefi; then configurations+=(tarboot-uefi); fi
    if selected secure-uefi; then configurations+=(secure-uefi); fi
    ((${#configurations[@]} > 0)) || return 0
    if kernel_boot_set "$arch" "${configurations[@]}"; then
        for configuration in "${configurations[@]}"; do
            case "$configuration" in
                soc-chain) soc_chain "$arch";;
                tarboot-uefi|secure-uefi) tarboot_uefi "$arch" "$configuration";;
            esac
        done
    fi
}

status=0
for arch in "${architectures[@]}"; do
    case "$arch" in
        aarch64) system=aarch64;;
        x64) system=x86_64
            # QEMU's emulated x64 processors lack the speculation controls
            # section 5.1 mandates; on an x64 machine that offers KVM, boot
            # the host processor through it instead. BOOT_X64_CPU stays the
            # operator's override. The tarboot chains read x64_kvm rather than
            # parsing BOOT_X64_CPU's command-line words back apart.
            x64_kvm=0
            if [[ -z ${BOOT_X64_CPU:-} && $(uname -m) == x86_64 && -w /dev/kvm ]]; then
                BOOT_X64_CPU="-accel kvm -cpu host"
                export BOOT_X64_CPU
                x64_kvm=1
            fi;;
        rv64) system=riscv64;;
    esac

    # The guest configurations carry the signed W0 set when it assembles,
    # exactly as they do in a full run.
    if selected stock || selected signed-w0 || { [[ $arch == x64 ]] && selected secure-capable; }; then
        boot_set "$arch" || true
    fi
    case "$arch" in
        aarch64)
            if selected stock; then
                boot aarch64 stock edk2-aarch64-code.fd edk2-arm-vars.fd \
                    -machine virt,gic-version=3 -cpu cortex-a72 -device ramfb
            fi;;
        x64)
            if selected stock; then
                boot x64 stock edk2-x86_64-code.fd edk2-i386-vars.fd -machine q35 -vga std
            fi
            if selected secure-capable; then
                boot x64 secure-capable edk2-x86_64-secure-code.fd edk2-i386-vars.fd \
                    -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on -vga std
            fi;;
        rv64)
            if selected stock; then
                boot rv64 stock edk2-riscv-code.fd edk2-riscv-vars.fd -machine virt -device ramfb
            fi;;
    esac
    if selected signed-w0; then signed_w0_result "$arch"; fi

    if selected staged-kernel || any_chain_selected; then compose "$arch"; fi
    if selected staged-kernel; then staged_kernel "$arch"; fi
    run_probes "$arch"
    run_tarboot_chains "$arch"
done
tree_held
return_record
exit $status
