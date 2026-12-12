#!/bin/sh
# Measure static frames, not high-water stack usage along a chain of calls.
# Two budgets: the dispatch path's own small frames, and one for every
# function of the module and of the heart instantiated in StackFrames.swift,
# so nothing puts a queue-sized value on a kernel stack (section 8.3 gives a
# thread 24 KiB on x64 and rv64).
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
src=$here/../Sources/TarwinSched
time_src=$(CDPATH= cd -- "$(dirname -- "$0")/../../tarwin-time/Sources/TarwinTime" && pwd)
swiftc=${EMBEDDED_SWIFTC:?set EMBEDDED_SWIFTC to a freestanding Swift compiler}
clang=${EMBEDDED_CLANG:-$(dirname "$(command -v "$swiftc")")/clang}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for arch in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    mkdir "$out/$arch"
    tarwin_sched_compile "$swiftc" -target "$arch" -enable-experimental-feature Embedded -no-allocations \
        -wmo -Osize -parse-as-library -swift-version 6 -strict-concurrency=complete \
        -module-name TarwinTime -emit-module -emit-module-path "$out/$arch/TarwinTime.swiftmodule" \
        -c "$time_src"/*.swift -o "$out/$arch/time.o"
    tarwin_sched_compile "$swiftc" -target "$arch" -enable-experimental-feature Embedded -no-allocations \
        -wmo -Osize -parse-as-library -swift-version 6 -strict-concurrency=complete \
        -enable-experimental-feature RawLayout \
        -module-name TarwinSched -I "$out/$arch" -emit-module \
        -emit-module-path "$out/$arch/TarwinSched.swiftmodule" -emit-ir "$src"/*.swift -o "$out/$arch/cpu.ll"
    tarwin_sched_compile "$clang" -target "$arch" -Wno-override-module -Os -fstack-usage -c "$out/$arch/cpu.ll" -o "$out/$arch/cpu.o"
    tarwin_sched_compile "$swiftc" -target "$arch" -enable-experimental-feature Embedded -no-allocations \
        -wmo -Osize -parse-as-library -swift-version 6 -strict-concurrency=complete \
        -module-name StackFrames -I "$out/$arch" -emit-ir "$here/StackFrames.swift" -o "$out/$arch/frames.ll"
    tarwin_sched_compile "$clang" -target "$arch" -Wno-override-module -Os -fstack-usage -c "$out/$arch/frames.ll" -o "$out/$arch/frames.o"
    awk -F '\t' -v arch="$arch" '
        $2 !~ /^[0-9]+$/ || $2 > 4096 || $3 != "static" {
            print arch ": exceeds the 4096 byte static frame budget: " $0 > "/dev/stderr"
            failed = 1
        }
        $2 > largest { largest = $2 }
        END { print arch ": largest frame: " largest " bytes in " NR " functions"; exit failed }
    ' "$out/$arch/cpu.su" "$out/$arch/frames.su"
    awk -F '\t' -v arch="$arch" '
        $1 ~ /BootstrapCPUV(6select|12nextSliceEnd|7running|4find|3key|6create|6remove|4wake)/ {
            # select inlines the candidate search and the sibling admission.
            limit = $1 ~ /6select/ ? 1024 : 128
            if ($2 !~ /^[0-9]+$/ || $2 > limit || $3 != "static") {
                print arch ": exceeds " limit " byte static frame budget: " $0 > "/dev/stderr"
                failed = 1
            }
            if ($1 !~ /\.cold\.[0-9]+$/) {
                if ($1 ~ /6select/ && !select++) print arch ": select: " $2 " bytes"
                if ($1 ~ /12nextSliceEnd/ && !slice++) print arch ": nextSliceEnd: " $2 " bytes"
            }
        }
        END { if (!select || !slice) print "missing scheduler frame reports" > "/dev/stderr"
              exit failed || !select || !slice }
    ' "$out/$arch/cpu.su"
    # The coordinator's generic operations exist only as the specializations
    # StackFrames.swift instantiates; each entry must have been measured.
    awk -F '\t' -v arch="$arch" '
        $1 ~ /stack_frames_(compose|frequency_pass|cluster_throttle|wake|idle_pull|balance|thread_operations|target_meter)$/ {
            name = $1; sub(/^.*stack_frames_/, "", name)
            if (!seen[name]++) { count++; report = report " " name "=" $2 }
        }
        END { print arch ": coordinator entries:" report
              if (count != 8) { print arch ": missing coordinator frame reports" > "/dev/stderr"; exit 1 } }
    ' "$out/$arch/frames.su"
    # A specialization the entry did not absorb is a frame of its own.
    grep -c 'SchedulerSMPCoordinator' "$out/$arch/frames.su" |
        sed "s/^/$arch: coordinator specializations measured apart: /"
done
