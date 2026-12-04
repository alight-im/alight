#!/bin/sh
# Boot a composed kernel image under QEMU and report the stage it reached.
#
#   boot-check.sh <aarch64|x64|rv64> <directory holding tarwin-kernel-<arch>.img/.elf> [seed|-] [panic|preempt|observe|guard|shootdown]
#
# The image is staged by tarwin-image-stage exactly as tarboot hands a kernel
# over (Tarwin §6.6, §7.6): relocated for a drawn virtual base, placed at a
# drawn physical position, entered at its physical entry with a TBIB. The
# check passes when the kernel published the `processors` stage in its boot
# record: it admitted the handoff, built its tables, crossed to its virtual
# base, drew the startup ranges, mapped the direct map, dropped the
# transition window, installed its trap vectors, handed physical memory to
# the page allocator, moved the first thread onto its placed stack, gave the
# boot processor its clock, timer and run queue, switched to the startup
# thread, established the kernel heap in the randomized allocator range and
# had it answer the startup check of Tarwin section 14 (zero-filled, distinct
# allocations; large ones from the large region; a counted object destroyed
# exactly once; freed memory held in quarantine; exact job charges) — and
# took no exception on the way.
#
# On aarch64 and rv64 the kernel is handed the emulated machine's own device
# tree (QEMU's `dumpdtb`), the way tarboot hands over the firmware's.
#
# With `lockup` the image is the lockup-probe variant (build-kernel.sh
# with TARWIN_KERNEL_LOCKUP_PROBE=1), staged like `panic`. Its first boot
# wedges processor 1 with interrupts masked once the machine is up; a
# healthy neighbour's timer interrupt finds the hard lockup inside 20 s
# and panics with TARWIN-P0006 (Tarwin §30.2 item 2), the record is
# written and the machine resets. The boot after the reset wedges nothing
# and finds the record. x64 boots one processor in this composition, so a
# hard lockup has no observer there and the mode is refused.
# With `panic` the image is the fault-probe variant (build-kernel.sh with
# TARWIN_KERNEL_FAULT_PROBE=1), staged with a panic-record extent. Its first
# boot faults in kernel mode after the bootstrap; the kernel panics, writes
# the panic record and resets through firmware (Tarwin §30.1, §28.4). The
# check passes when the boot after the reset reached the `processors` stage and
# published the cause it found in the record: the record was written,
# committed, preserved across the warm reset and read back.
#
# With `guard` the image is the guard-probe variant (build-kernel.sh with
# TARWIN_KERNEL_GUARD_PROBE=1), staged like `panic`. Its first boot takes an
# allocation above 64 KiB from the kernel heap, writes its last byte and
# then the byte after it, which is in the allocation's guard page (Tarwin
# §14.4). The check passes like `panic`: only a fault at that write leaves
# the record the boot after the reset finds.
#
# With `shootdown` the image is the shootdown-probe variant (build-kernel.sh
# with TARWIN_KERNEL_SHOOTDOWN_PROBE=1; aarch64 and rv64), staged like
# `panic`. An allocation above 64 KiB is written on the boot processor and
# read on every other one, each sent to it by a remote call (Tarwin §18.3);
# the kernel then publishes the `crossProcessor` stage. On the first boot
# the allocation is then freed and, once the quarantine has moved on, the
# other processors are sent to read it again. The check passes when the
# boot after the reset reached the `crossProcessor` stage and found a panic
# record: the freed page was gone from the kernel's tables and from the
# translations each processor had cached, so the read faulted. A kernel on
# which a processor still reads the freed memory leaves no record.
#
# With `preempt` the image is the preemption-probe variant (build-kernel.sh
# with TARWIN_KERNEL_PREEMPT_PROBE=1): two kernel threads that never yield,
# each waiting to see the other make progress. The check passes when the
# kernel published the `preempted` stage: the timer interrupt took the
# processor from each thread and the run queue gave it to the other,
# repeatedly (Tarwin §12.9, §17).
#
# With `observe` the image is the observation-probe variant (build-kernel.sh
# with TARWIN_KERNEL_OBSERVE_PROBE=1), staged with a panic-record extent. Its
# first boot turns on the context-switch and interrupt trace classes, runs
# the preemption probe and then faults in kernel mode. The check passes when
# the boot after the reset finished the probe again and published what it
# read in the previous record's tails (Tarwin §28.1, §28.2, §28.4): log
# entries, the newest of them the diagnostic the record names as its cause,
# and context-switch, interrupt and wake-up trace records. The tails were
# written
# from the live rings by the panicking kernel, preserved across the warm
# reset and parsed back.
#
# qemu-system-<arch>, llvm-nm and swift are found on PATH; TARWIN_IMAGE_STAGE
# names a built tarwin-image-stage. The emulated processor has to implement
# what the architecture packages require: QEMU 10.1 or later (rv64 shadow
# stacks; aarch64 `max`). On x64 the kernel refuses a processor without the
# speculation controls of Tarwin §5.1, which QEMU's own processors lack:
# BOOT_X64_CPU names the accelerator and processor to use instead
# (for example "-accel kvm -cpu host").
set -eu
[ $# -ge 2 ] || { echo "usage: boot-check.sh <aarch64|x64|rv64> <directory> [seed|-] [panic|preempt|observe|guard|shootdown|lockup]" >&2; exit 2; }
arch=$1; out=$2; seed=${3:-}; mode=${4:-boot}
[ "$seed" = - ] && seed=
variant=; reboot=-no-reboot
case $mode in
    boot) ;;
    panic) variant=-probe; reboot= ;;
    preempt) variant=-preempt ;;
    observe) variant=-observe; reboot= ;;
    guard) variant=-guard; reboot= ;;
    shootdown) variant=-shootdown; reboot= ;;
    lockup) variant=-lockup; reboot= ;;
    *) echo "boot-check: unknown mode $mode" >&2; exit 2 ;;
esac
# A hard lockup is found only after its 20 s interval; everything faster
# is long over in the default five.
if [ "$mode" = lockup ]; then BOOT_SECONDS=${BOOT_SECONDS:-40}; fi
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tarwin=$(CDPATH= cd -- "$here/../../../tarwin" && pwd)
tool() {
    found=$(command -v "$1" || true)
    [ -n "$found" ] || { echo "boot-check: $1 is required on PATH" >&2; exit 2; }
    printf '%s\n' "$found"
}
nm=$(tool "${NM:-llvm-nm}")
stage=${TARWIN_IMAGE_STAGE:-}
if [ -z "$stage" ]; then
    nice -n 10 swift build -j 2 -c release --package-path "$tarwin/tarwin-image" \
        --product tarwin-image-stage >&2
    stage="$(swift build -c release --package-path "$tarwin/tarwin-image" --show-bin-path)/tarwin-image-stage"
fi

image="$out/tarwin-kernel-$arch$variant.img"; elf="$out/tarwin-kernel-$arch$variant.elf"
ram="$out/tarwin-kernel-$arch$variant.ram"; log="$out/boot-$arch$variant.log"
monitor="$out/boot-$arch$variant.monitor"
case $arch in
    aarch64)
        qemu=$(tool qemu-system-aarch64); load=0x41000000; memory=0x40000000:0x8000000; extra=
        board=virt,virtualization=on,gic-version=3; processors=${BOOT_PROCESSORS:-4}
        machine="-machine $board -cpu max -device loader,file=$ram,addr=$load,force-raw=on -device loader,addr=$load,cpu-num=0" ;;
    x64)
        qemu=$(tool qemu-system-x86_64); load=0x100000; memory=0x100000:0x7000000; extra=
        processors=1
        machine="-machine q35 ${BOOT_X64_CPU:--cpu max} $reboot -kernel $ram" ;;
    rv64)
        qemu=$(tool qemu-system-riscv64); load=0x80000000; memory=0x80000000:0x8000000
        # The staging code stands in for the SBI firmware; with the virt
        # machine's CLINT it answers SBI HSM, which starts the other harts.
        extra="--machine-entry --machine-clint 0x2000000"
        # AIA with an interrupt file per hart is part of the rv64 baseline
        # (§5.1); the kernel's interprocessor interrupts are its messages.
        board=virt,aia=aplic-imsic; processors=${BOOT_PROCESSORS:-4}
        machine="-machine $board -cpu max -bios none -kernel $ram" ;;
    *) echo "boot-check: unknown architecture $arch" >&2; exit 2 ;;
esac
if [ "$arch" != x64 ]; then
    # The machine's device tree, as the emulator itself describes it.
    tree="$out/boot-$arch.dtb"
    "$qemu" -machine "$board,dumpdtb=$tree" -cpu max -m 128M -smp "$processors" -display none > /dev/null 2>&1 || true
    [ -s "$tree" ] || { echo "boot-check: $qemu did not write its device tree" >&2; exit 1; }
    extra="$extra --device-tree $tree"
fi
if [ "$mode" = panic ] || [ "$mode" = observe ] || [ "$mode" = guard ] || [ "$mode" = shootdown ] || [ "$mode" = lockup ]; then
    extra="$extra --panic-record 0x100000"
    # QEMU's virt machine has a SiFive test finisher there; the staging code
    # stands in for the SBI firmware's system reset with it.
    [ "$arch" = rv64 ] && extra="$extra --machine-reset 0x100000"
fi
extra="$extra --debug-console"
ram_start=${memory%%:*}; ram_size=${memory#*:}
panic_bytes=0
if [ "$mode" = panic ] || [ "$mode" = observe ] || [ "$mode" = guard ] || [ "$mode" = shootdown ] || [ "$mode" = lockup ]; then
    panic_bytes=0x100000
fi
# tarwin-image-stage's --debug-console mode is 640x480x32 immediately before
# the panic-record extent: 300 4 KiB pages, also a whole number of 16 KiB pages.
framebuffer=$(printf '0x%x' $((ram_start + ram_size - panic_bytes - 0x12c000)))

# shellcheck disable=SC2086
placed=$("$stage" "$arch" "$image" "$ram" --load "$load" --ram "$memory" $extra ${seed:+--seed "$seed"})
printf '%s\n' "$placed"
physical=$(printf '%s\n' "$placed" | sed -n 's/^ *physical \([0-9a-f]*\) .*/\1/p')
record=$("$nm" "$elf" | sed -n 's/^\([0-9a-f]*\) . __tarwin_boot_record$/\1/p')
[ -n "$physical" ] && [ -n "$record" ] || { echo "boot-check: no placement or record symbol" >&2; exit 1; }
word=$(printf '0x%x' $((0x$physical + 0x$record + 4088)))
previous=$(printf '0x%x' $((0x$physical + 0x$record + 4072)))
tails=$(printf '0x%x' $((0x$physical + 0x$record + 4064)))
wakes=$(printf '0x%x' $((0x$physical + 0x$record + 4056)))

# shellcheck disable=SC2086
digits_at=$(printf '0x%x' $((0x$physical + 0x$record + 4080)))
# shellcheck disable=SC2086
(sleep "${BOOT_SECONDS:-5}"; echo "xp /1gx $word"; echo "xp /1gx $previous"; echo "xp /1gx $tails"; echo "xp /1gx $wakes"; echo "xp /1wx $framebuffer"; echo "xp /1wx $digits_at"; sleep 1; echo quit) |
    "$qemu" $machine -m 128M -smp "$processors" -display none -serial null -monitor stdio \
        -d int -D "$log" > "$monitor" 2>&1 || true
value=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 1p)
code=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 2p)
# Machine-mode firmware entry on rv64 and the x64 mode switch take no
# exception either; any exception record means the kernel faulted. The
# timer's interrupts are not exceptions: an aarch64 IRQ, an asynchronous
# rv64 trap, an x64 vector of 32 or above. Nor is a call to firmware (an
# aarch64 secure monitor call, an rv64 supervisor environment call), which
# is how the kernel starts its other processors.
faults=$(grep -E 'Taking exception|riscv_cpu_do_interrupt|check_exception|^ *[0-9]+: v=' "$log" |
    grep -c -v -E 'Taking exception [0-9]+ \[(IRQ|Secure Monitor Call)\]|async:1|desc=supervisor_ecall|: v=[2-9a-f][0-9a-f] ' || true)
held=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 3p)
pixel=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 5p)
echo "stage word $word = ${value:-unreadable}, previous panic ${code:-unreadable}, exceptions $faults"
case $pixel in
    *[!0]*) ;;
    *) echo "boot-check: $arch did not draw its early console line in the framebuffer" >&2; exit 1 ;;
esac
if [ "$mode" = observe ]; then
    # The tails word, high to low 16 bits each: newest log entry is the
    # record's cause, interrupt records, context-switch records, log entries.
    echo "previous panic tails ${held:-unreadable}"
    named=$(printf '%s' "$held" | cut -c1-4); interrupts=$(printf '%s' "$held" | cut -c5-8)
    switches=$(printf '%s' "$held" | cut -c9-12); entries=$(printf '%s' "$held" | cut -c13-16)
    woken=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 4p)
    echo "previous panic wake records ${woken:-unreadable}"
    [ "$value" = 54415257494e0008 ] && [ "$code" = 502d4e4957524154 ] && [ "$faults" != 0 ] &&
        [ "$named" = 0001 ] && [ $((0x${interrupts:-0})) -ge 2 ] &&
        [ $((0x${switches:-0})) -ge 2 ] && [ $((0x${entries:-0})) -ge 2 ] &&
        [ $((0x${woken:-0})) -ge 1 ] || {
        echo "boot-check: $arch did not find its log and trace in the panic record" >&2; exit 1; }
    echo "boot-check: $arch panicked and found its log and trace tails in the panic record"
    exit 0
fi
if [ "$mode" = shootdown ]; then
    [ "$processors" -ge 2 ] || { echo "boot-check: shootdown needs more than one processor" >&2; exit 2; }
    [ "$value" = 54415257494e0009 ] && [ "$code" = 502d4e4957524154 ] && [ "$faults" != 0 ] || {
        echo "boot-check: $arch did not fault where another processor read freed memory and find its panic record" >&2; exit 1; }
    echo "boot-check: $arch read shared memory on every processor, faulted on it once freed and found its panic record"
    exit 0
fi
if [ "$mode" = lockup ]; then
    [ "$arch" != x64 ] || { echo "boot-check: lockup needs more than the one processor x64 composes" >&2; exit 2; }
    # Bytes 8 to 11 of the previous panic's code, one 32-bit word: "0006",
    # the lockup diagnostic's number — not a fault's or an assertion's.
    digits=$(sed -n 's/^[0-9a-f]*: 0x\([0-9a-f]*\).*/\1/p' "$monitor" | tr -d '\r' | sed -n 6p)
    echo "previous panic code digits ${digits:-unreadable}"
    [ "$value" = 54415257494e0007 ] && [ "$code" = 502d4e4957524154 ] && [ "$digits" = 36303030 ] || {
        echo "boot-check: $arch did not panic with TARWIN-P0006, reset and find its record" >&2; exit 1; }
    echo "boot-check: $arch wedged a processor, panicked with TARWIN-P0006 on the hard lockup and found its record"
    exit 0
fi
if [ "$mode" = panic ] || [ "$mode" = guard ]; then
    # "TARWIN-P", the first eight bytes of a section 35 panic code.
    [ "$value" = 54415257494e0007 ] && [ "$code" = 502d4e4957524154 ] && [ "$faults" != 0 ] || {
        echo "boot-check: $arch did not panic, reset and find its panic record" >&2; exit 1; }
    echo "boot-check: $arch panicked, reset and found its panic record"
    exit 0
fi
reached=54415257494e0007; name=processors
[ "$mode" = preempt ] && { reached=54415257494e0008; name=preempted; }
[ "$value" = "$reached" ] && [ "$code" = 0000000000000000 ] && [ "$faults" = 0 ] || {
    echo "boot-check: $arch did not reach the $name stage" >&2; exit 1; }
echo "boot-check: $arch reached the $name stage"
