#!/bin/sh
# Compile LibTesseraNative to object code for the three kernel targets as
# Embedded Swift with allocation forbidden: the profile a native Tarwin
# program's LibTessera is built in. A construct that would allocate, need the
# runtime or need an existential fails the compile. Every target/module row
# is attempted even when an earlier row failed, so one regression cannot hide
# the state of the rest of the matrix. An empty-source preflight for each
# target separates missing Embedded Swift equipment from a LibTessera compile
# failure; a preflight failure is reported with the host suite's
# missing-equipment status after the other targets have run.
#
#   check-embedded.sh [aarch64|x64|rv64 ...]
set -eu
tests=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$tests/embedded.sh"
[ $# -gt 0 ] || set -- aarch64 x64 rv64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
failures=
preflight_failures=

add_failure() {
    case " $failures " in
        *" $1 "*) ;;
        *) failures="$failures $1" ;;
    esac
}

check_architecture() {
    arch=$1
    target_of "$arch"
    dir="$work/$arch"
    mkdir -p "$dir"

    : >"$dir/preflight.swift"
    echo "PREFLIGHT $target:embedded-preflight"
    if ! compile -module-name LibTesseraEmbeddedPreflight -emit-module \
        -emit-module-path "$dir/LibTesseraEmbeddedPreflight.swiftmodule" \
        "$dir/preflight.swift"; then
        return 2
    fi

    target_failed=0
    if ! build_library_modules; then
        failures="$failures$built_module_failures"
        target_failed=1
    fi

    # A generic method is only checked where it is specialised, so the
    # objects are built from a copy in which every method of the surface is
    # declared for the gate a native image has. Each method is then compiled
    # to machine code under the profile, called from somewhere or not.
    mkdir -p "$dir/native"
    copy_failed=0
    for source in $(library_sources libtessera/Sources/LibTesseraNative); do
        if ! sed -e 's/^extension LibTessera {$/extension LibTessera where G == NativeHardwareGate {/' \
            -e 's/<G: NativeGate, /</' -e 's/<G: NativeGate>(/(/' \
            "$source" >"$dir/native/${source##*/}"; then
            copy_failed=1
        fi
    done
    if ! {
        printf 'import LibTesseraTarwin\npublic typealias G = NativeHardwareGate\n'
        # Generic `ThreadTrace` bodies are not necessarily emitted without a
        # specialization. This copy-only root makes the thread-token read an
        # object-level fact the link check below can require.
        printf 'public func libtesseraEmbeddedThreadTokenCompileCheck() -> UInt64 { currentArchitecturalThreadToken() }\n'
    } >"$dir/native/NativeImageGate.swift"; then
        copy_failed=1
    fi
    if [ "$copy_failed" != 0 ] || ! grep -l 'where G == NativeHardwareGate' "$dir/native"/*.swift >/dev/null; then
        add_failure "$target:LibTesseraNative"
        return 1
    fi

    echo "COMPILE $target:LibTesseraNative"
    if ! compile -D TARWIN_NATIVE_IMAGE -module-name LibTesseraNative -c "$dir/native"/*.swift \
        -o "$dir/LibTesseraNative.o"; then
        add_failure "$target:LibTesseraNative"
        return 1
    fi

    # The counter read is the one piece that is not Swift: it assembles for
    # the target to exactly one counter instruction, defines the symbol the
    # library leaves undefined, and the two link. Symbol inspection of the
    # native object is independent of the counter object, so a failure in one
    # does not suppress evidence from the other.
    counter_ok=1
    # shellcheck disable=SC2086
    if ! libtessera_compile "$clang" -target "$target" $asmflags \
        -c "$tarwin/libtessera/Sources/LibTesseraCounter/counter.S" -o "$dir/counter.o"; then
        add_failure "$target:LibTesseraCounter"
        counter_ok=0
    fi
    if [ "$counter_ok" = 1 ]; then
        case $arch in
            aarch64) instruction='mrs[[:space:]]+x0, CNTVCT_EL0' ;;
            x64) instruction='rdtsc' ;;
            rv64) instruction='rdtime[[:space:]]+a0' ;;
        esac
        disassembly=$(libtessera_compile "$objdump" -d "$dir/counter.o")
        # One counter instruction is necessary but not sufficient: the time
        # page's sequence check depends on the target's ordering sequence on
        # both sides of it. Match the mnemonic states in order inside the
        # counter function rather than accepting an unrelated barrier.
        if ! test "$(printf '%s\n' "$disassembly" | grep -Eic "[[:space:]]$instruction\$")" = 1 ||
            ! printf '%s\n' "$disassembly" | awk -v architecture="$arch" '
                /<libtessera_tarwin_counter>:/ { in_counter = 1; next }
                /<libtessera_tarwin_thread_pointer>:/ { in_counter = 0 }
                !in_counter { next }
                {
                    instruction = tolower($0)
                    if (architecture == "aarch64") {
                        if (step == 0 && instruction ~ /[[:space:]]dsb[[:space:]]+ishld$/) step = 1
                        else if (step == 1 && instruction ~ /[[:space:]]isb$/) step = 2
                        else if (step == 2 && instruction ~ /[[:space:]]mrs[[:space:]]+x0,[[:space:]]*cntvct_el0$/) step = 3
                        else if (step == 3 && instruction ~ /[[:space:]]isb$/) step = 4
                    } else if (architecture == "x64") {
                        if (step == 0 && instruction ~ /[[:space:]]lfence$/) step = 1
                        else if (step == 1 && instruction ~ /[[:space:]]rdtsc$/) step = 2
                        else if (step == 2 && instruction ~ /[[:space:]]lfence$/) step = 3
                    } else {
                        if (step == 0 && instruction ~ /[[:space:]]fence[[:space:]]+iorw,[[:space:]]*iorw$/) step = 1
                        else if (step == 1 && instruction ~ /[[:space:]]rdtime[[:space:]]+a0$/) step = 2
                        else if (step == 2 && instruction ~ /[[:space:]]fence[[:space:]]+iorw,[[:space:]]*iorw$/) step = 3
                    }
                }
                END {
                    expected = architecture == "aarch64" ? 4 : 3
                    if (step == expected) exit 0
                    exit 1
                }
            '; then
            add_failure "$target:LibTesseraCounter"
            counter_ok=0
        fi
    fi

    symbols_ok=1
    if ! libtessera_compile "$nm" -u "$dir/LibTesseraNative.o" | grep -Eq ' U libtessera_tarwin_counter$'; then
        add_failure "$target:LibTesseraNative"
        symbols_ok=0
    fi
    if ! libtessera_compile "$nm" -u "$dir/LibTesseraNative.o" | grep -Eq ' U libtessera_tarwin_thread_pointer$'; then
        add_failure "$target:LibTesseraNative"
        symbols_ok=0
    fi
    [ "$counter_ok" = 1 ] && [ "$symbols_ok" = 1 ] || return 1

    if ! libtessera_compile "$lld" -r "$dir/LibTesseraNative.o" "$dir/counter.o" -o "$dir/linked.o"; then
        add_failure "$target:LibTesseraNative"
        return 1
    fi
    if ! libtessera_compile "$nm" "$dir/linked.o" | grep -Eq ' T libtessera_tarwin_counter$'; then
        add_failure "$target:LibTesseraNative"
        return 1
    fi
    if ! libtessera_compile "$nm" "$dir/linked.o" | grep -Eq ' T libtessera_tarwin_thread_pointer$'; then
        add_failure "$target:LibTesseraNative"
        return 1
    fi
    return "$target_failed"
}

for arch in "$@"; do
    if check_architecture "$arch"; then
        echo "LibTesseraNative: $target compiles as Embedded Swift without allocation"
    else
        arch_status=$?
        if [ "$arch_status" -eq 2 ]; then
            echo "LibTessera Embedded Swift preflight: $target failed" >&2
            preflight_failures="$preflight_failures $target:embedded-preflight"
        fi
    fi
done

if [ -n "$preflight_failures" ]; then
    echo "LibTessera Embedded Swift preflight FAILED for:$preflight_failures" >&2
fi
if [ -n "$failures" ]; then
    # Rows compiled after a successful preflight are implementation evidence;
    # missing equipment on another target must not hide them. Only a matrix
    # with no implementation failure is classified solely as unavailable
    # toolchain equipment.
    echo "LibTessera Embedded Swift compile FAILED for:$failures" >&2
    exit 1
fi
if [ -n "$preflight_failures" ]; then
    exit 2
fi
