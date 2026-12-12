#!/bin/bash
# Build the composed Tarwin kernel image for one architecture with the tree's
# own composition (`tessera/build/tarwin-kernel/build-kernel.sh`):
#
#   compose-kernel.sh <aarch64|x64|rv64> <output directory> <tool build directory> [probe|preempt|observe|guard|shootdown|lockup]
#
# With `probe`, `preempt`, `observe`, `guard`, `shootdown` or `lockup` the
# image is that conformance variant of the composition
# (`TARWIN_KERNEL_FAULT_PROBE`, `TARWIN_KERNEL_PREEMPT_PROBE`,
# `TARWIN_KERNEL_OBSERVE_PROBE`, `TARWIN_KERNEL_GUARD_PROBE`,
# `TARWIN_KERNEL_SHOOTDOWN_PROBE`, `TARWIN_KERNEL_LOCKUP_PROBE`): the same
# kernel packages around a composition that provokes one kernel fault, runs
# two threads that never yield, traces those two threads and then faults,
# writes one byte past a large allocation, reads one across every processor
# and again after it is freed, or wedges one processor with its interrupts
# masked. Its names end in `-probe`, `-preempt`, `-observe`, `-guard`,
# `-shootdown` or `-lockup`.
#
# Leaves `tarwin-kernel-<arch>.img` (unsigned kernel image) and `.elf` in the
# output directory and prints one word:
#
#   complete            every kernel package is linked in
#   partial-kernel      the image links only without the packages listed in
#                       `tarwin-kernel-<arch>.excluded`, which do not compile
#                       in the kernel profile
#   kernel-unbuildable  no image; the reason is in `compose-<arch>.log`
#
# Objects are kept in the output directory and reused while their sources are
# unchanged. Needs the toolchain of `toolchain.sh`.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
packages=$(CDPATH= cd -- "$here/../../.." && pwd)
usage="usage: compose-kernel.sh <aarch64|x64|rv64> <output directory> <tool build directory> [probe|preempt|observe|guard|shootdown|lockup]"
arch=${1:?$usage}
output=${2:?$usage}
tools=${3:?$usage}
variant=()
case "${4:-}" in
    "") name=$arch;;
    probe) name=$arch-probe variant=(TARWIN_KERNEL_FAULT_PROBE=1);;
    preempt) name=$arch-preempt variant=(TARWIN_KERNEL_PREEMPT_PROBE=1);;
    observe) name=$arch-observe variant=(TARWIN_KERNEL_OBSERVE_PROBE=1);;
    guard) name=$arch-guard variant=(TARWIN_KERNEL_GUARD_PROBE=1);;
    shootdown) name=$arch-shootdown variant=(TARWIN_KERNEL_SHOOTDOWN_PROBE=1);;
    lockup) name=$arch-lockup variant=(TARWIN_KERNEL_LOCKUP_PROBE=1);;
    *) echo "$usage" >&2; exit 2;;
esac
. "$here/toolchain.sh"
mkdir -p "$output" "$tools"

tarwin_conformance_compile swift build -j 2 -c release --package-path "$packages/tarwin/tarwin-image" \
    --scratch-path "$tools/tarwin-image" --product tarwin-image-link >&2
linker=$(tarwin_conformance_compile swift build -j 2 -c release --package-path "$packages/tarwin/tarwin-image" \
    --scratch-path "$tools/tarwin-image" --show-bin-path)/tarwin-image-link

# One composition, allowed to leave out what does not compile: the list of
# what it left out says whether the image is complete. (A package that fails
# is recompiled, with every package after it, by each composition, so asking
# first for a complete image would cost that twice.)
compose() {
    rm -f "$output/tarwin-kernel-$name.img" "$output/tarwin-kernel-$name.excluded"
    runharness env PATH="$bin:$PATH" SWIFTC="$swiftc" TARWIN_IMAGE_LINK="$linker" TARWIN_KERNEL_PARTIAL=1 \
        ${variant[@]+"${variant[@]}"} \
        sh "$packages/tessera/build/tarwin-kernel/build-kernel.sh" "$arch" "$output" \
        >"$output/compose-$name.log" 2>&1 && [[ -s $output/tarwin-kernel-$name.img ]]
}

# The modules the composition left out whose compile ended without a
# diagnostic or in a compiler crash: the compiler failing (a signal, a source
# file that could not be read), not a package that does not compile in the
# kernel profile. The composition remembers a failed module until its sources
# change, so each one's remembered failure is forgotten here.
unreliable() {
    local module log
    [[ -s $output/tarwin-kernel-$name.excluded ]] || return 0
    while read -r module; do
        log=$output/obj-$arch/$module.log
        if ! grep -aq 'error:' "$log" 2>/dev/null \
            || grep -aq 'Program crashed\|Stack dump:\|error reading input file\|error opening input file' "$log"; then
            rm -f "$output/obj-$arch/$module.failed"
            echo "$module"
        fi
    done <"$output/tarwin-kernel-$name.excluded"
}

# A composition that left no image and said nothing about why was stopped
# from outside (a signal, a file system that went away under it): no verdict.
stopped() {
    [[ $built == 0 ]] && ! grep -aq 'build-kernel:\|error' "$output/compose-$name.log"
}

built=0
compose && built=1
crashed=$(unreliable)
if [[ -n $crashed ]] || stopped; then
    if [[ -n $crashed ]]; then
        echo "compose-kernel.sh: the compiler failed on" $crashed "without refusing the source; composing again" >&2
    else
        echo "compose-kernel.sh: the composition ended without an image or a diagnostic; composing again" >&2
    fi
    built=0
    compose && built=1
    crashed=$(unreliable)
    if [[ -n $crashed ]]; then
        echo "compose-kernel.sh: the compiler fails on" $crashed "(see $output/obj-$arch); no verdict on the composition" >&2
        exit 2
    fi
    if stopped; then
        echo "compose-kernel.sh: the composition ends without an image or a diagnostic (see $output/compose-$name.log); no verdict on it" >&2
        exit 2
    fi
fi
if [[ $built == 1 ]]; then
    if [[ -s $output/tarwin-kernel-$name.excluded ]]; then echo partial-kernel; else echo complete; fi
else
    rm -f "$output/tarwin-kernel-$name.img"
    echo kernel-unbuildable
fi
