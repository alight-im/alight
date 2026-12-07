#!/bin/sh
# Compile the panic, watchdog and recovery subsystem and the kernel's panic
# entries in the no-allocation Embedded Swift profile on every Tarwin target,
# and link the entries with the stack protector's runtime. The panic path
# in particular must never reach the allocator; hosted tests cannot show that.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
compiler=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
tools=$(dirname -- "$compiler")
nm=${NM:-$tools/llvm-nm}
linker=${LD:-$tools/ld.lld}
security=$(CDPATH= cd -- "$root/../tarwin-security" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

compile_one() {
    module=$1
    directory=$2
    target=$3
    stage=$4
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module -Xfrontend -function-sections \
        -no-allocations -wmo -Osize -parse-as-library \
        -module-name "$module" -I "$stage" \
        -emit-module -emit-module-path "$stage/$module.swiftmodule" \
        -emit-object -o "$stage/$module.o" "$directory"/*.swift
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    stage=$out/$target
    mkdir "$stage"
    compile_one KCore "$root/../kcore/Sources/KCore" "$target" "$stage"
    compile_one TarwinPanic "$root/Sources/TarwinPanic" "$target" "$stage"
    compile_one TarwinPanicEntry "$root/Sources/TarwinPanicEntry" "$target" "$stage"
    compile_one TarwinWatchdogEntry "$root/Sources/TarwinWatchdogEntry" "$target" "$stage"
    compile_one TarwinCriticalEntry "$root/Sources/TarwinCriticalEntry" "$target" "$stage"
    echo "$target: TarwinPanic, TarwinPanicEntry, TarwinWatchdogEntry and TarwinCriticalEntry compile in no-allocation Embedded Swift"

    # The entries linked the way the kernel links (unreferenced sections
    # dropped), with everything the entry module defines kept: the only
    # symbols left for the kernel composition to supply are the platform's.
    "$nm" --defined-only "$stage/TarwinPanicEntry.o" | awk '$2 == "T" { print $3 }' >"$stage/entries"
    for symbol in tarwin_stack_check_failed tarwin_panic_stop tarwin_panic_in_progress \
        tarwin_panic_capture_register_byte tarwin_panic_capture_frame \
        tarwin_assertion_failed tarwin_assert tarwin_allocator_corruption tarwin_lock_order_cycle
    do
        grep -Fxq "$symbol" "$stage/entries" || {
            echo "$target: the panic entries do not define $symbol" >&2; exit 1; }
    done
    sed 's/^/--undefined=/' "$stage/entries" >"$stage/roots"
    "$linker" --gc-sections -e tarwin_stack_check_failed "@$stage/roots" --error-limit=0 \
        "$stage/TarwinPanicEntry.o" "$stage/TarwinPanic.o" "$stage/KCore.o" \
        -o "$stage/entries.elf" 2>"$stage/link.log" || true
    # Compiler-emitted calls to the freestanding C memory routines and the
    # stack protector's symbols are the kernel's own (sections 8.2, 25.2).
    sed -n 's/.*undefined symbol: //p' "$stage/link.log" | sort -u \
        | grep -Ev '^(tarwin_panic_platform_[a-z_]+|mem(set|cpy|move|cmp)|__stack_chk_(fail|guard))$' \
        >"$stage/stray" || true
    if [ -s "$stage/stray" ]; then
        cat "$stage/stray" >&2
        echo "$target: the panic entries need symbols the platform boundary does not name" >&2
        exit 1
    fi
    grep -q 'undefined symbol: tarwin_panic_platform_' "$stage/link.log" || {
        cat "$stage/link.log" >&2
        echo "$target: the panic entries did not link up to the platform boundary" >&2; exit 1; }

    # The watchdog entries linked the same way. Their public symbols are the
    # roots; the only machine symbols they may need are the two platform
    # boundaries, the freestanding memory routines and the stack protector's.
    cat >"$stage/watchdog-entries" <<'EOF'
tarwin_watchdog_cpu_online
tarwin_watchdog_cpu_offline
tarwin_watchdog_cpu_enter_idle
tarwin_watchdog_cpu_exit_idle
tarwin_watchdog_note_scheduled
tarwin_watchdog_timer_interrupt
tarwin_watchdog_hard_source_arm
tarwin_watchdog_hard_source_disarm
tarwin_watchdog_hard_interrupt
tarwin_watchdog_pause
tarwin_watchdog_resume_detection
tarwin_watchdog_arm
tarwin_watchdog_service
tarwin_watchdog_next_service_time
tarwin_watchdog_suspend
tarwin_watchdog_resume
tarwin_watchdog_extend
tarwin_watchdog_hardware_present
tarwin_watchdog_take_reset_indication
EOF
    while IFS= read -r symbol; do
        "$nm" --defined-only "$stage/TarwinWatchdogEntry.o" | grep -Eq "[[:space:]]$symbol$" || {
            echo "$target: the watchdog entries do not define $symbol" >&2; exit 1; }
    done <"$stage/watchdog-entries"
    sed 's/^/--undefined=/' "$stage/watchdog-entries" >"$stage/watchdog-roots"
    "$linker" --gc-sections -e tarwin_watchdog_timer_interrupt "@$stage/watchdog-roots" --error-limit=0 \
        "$stage/TarwinWatchdogEntry.o" "$stage/TarwinPanicEntry.o" "$stage/TarwinPanic.o" "$stage/KCore.o"         -o "$stage/watchdog.elf" 2>"$stage/watchdog-link.log" || true
    sed -n 's/.*undefined symbol: //p' "$stage/watchdog-link.log" | sort -u \
        | grep -Ev '^(tarwin_(panic|watchdog)_platform_[a-z_]+|mem(set|cpy|move|cmp)|__stack_chk_(fail|guard))$' \
        >"$stage/watchdog-stray" || true
    if [ -s "$stage/watchdog-stray" ]; then
        cat "$stage/watchdog-stray" >&2
        echo "$target: the watchdog entries need symbols the platform boundaries do not name" >&2
        exit 1
    fi
    grep -q 'undefined symbol: tarwin_watchdog_platform_' "$stage/watchdog-link.log" || {
        cat "$stage/watchdog-link.log" >&2
        echo "$target: the watchdog entries did not link up to the platform boundary" >&2; exit 1; }
    echo "$target: the watchdog entries link with only tarwin_watchdog_platform_* and the panic platform left"

    # The critical-service entries linked the same way. Their public symbols
    # are the roots; the only machine symbols they may need are the critical
    # platform boundary, the panic entries and the freestanding runtime.
    cat >"$stage/critical-entries" <<'EOF'
tarwin_critical_register_supervisor
tarwin_critical_register
tarwin_critical_process_lost
tarwin_critical_process_ended
tarwin_critical_process_would_jetsam
tarwin_critical_restart_failed
tarwin_critical_next_deadline
tarwin_critical_poll
EOF
    while IFS= read -r symbol; do
        "$nm" --defined-only "$stage/TarwinCriticalEntry.o" | grep -Eq "[[:space:]]$symbol$" || {
            echo "$target: the critical-service entries do not define $symbol" >&2; exit 1; }
    done <"$stage/critical-entries"
    sed 's/^/--undefined=/' "$stage/critical-entries" >"$stage/critical-roots"
    "$linker" --gc-sections -e tarwin_critical_process_lost "@$stage/critical-roots" --error-limit=0 \
        "$stage/TarwinCriticalEntry.o" "$stage/TarwinPanicEntry.o" "$stage/TarwinPanic.o" "$stage/KCore.o" \
        -o "$stage/critical.elf" 2>"$stage/critical-link.log" || true
    sed -n 's/.*undefined symbol: //p' "$stage/critical-link.log" | sort -u \
        | grep -Ev '^(tarwin_(critical|panic)_platform_[a-z_]+|mem(set|cpy|move|cmp)|__stack_chk_(fail|guard))$' \
        >"$stage/critical-stray" || true
    if [ -s "$stage/critical-stray" ]; then
        cat "$stage/critical-stray" >&2
        echo "$target: the critical-service entries need symbols the platform boundaries do not name" >&2
        exit 1
    fi
    grep -q 'undefined symbol: tarwin_critical_platform_' "$stage/critical-link.log" || {
        cat "$stage/critical-link.log" >&2
        echo "$target: the critical-service entries did not link up to the platform boundary" >&2; exit 1; }
    echo "$target: the critical-service entries link with only tarwin_critical_platform_* and the panic platform left"

    # The stack protector's runtime (tarwin-security) calls
    # `tarwin_stack_check_failed` from `__stack_chk_fail`: linked with the
    # entries, that call resolves here.
    nice -n 10 "$compiler" -target "$target" \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -no-allocations -wmo -O -parse-as-library -module-name TarwinSecurity \
        -emit-object -o "$stage/TarwinSecurity.o" \
        "$security/Sources/TarwinSecurity"/*.swift \
        "$security/stack-protector/StackProtectorRuntime.swift"
    "$nm" --undefined-only "$stage/TarwinSecurity.o" | grep -q ' tarwin_stack_check_failed$' || {
        echo "$target: the stack protector's runtime no longer calls tarwin_stack_check_failed" >&2
        exit 1; }
    "$linker" -r "$stage/TarwinSecurity.o" "$stage/TarwinPanicEntry.o" "$stage/TarwinPanic.o" \
        "$stage/KCore.o" -o "$stage/linked.o"
    if "$nm" --undefined-only "$stage/linked.o" | grep -q ' tarwin_stack_check_failed$'; then
        echo "$target: __stack_chk_fail's panic entry stays unresolved after linking" >&2; exit 1
    fi
    echo "$target: the stack protector's failure reaches the panic entry; only tarwin_panic_platform_* is left to link"
done
