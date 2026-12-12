#!/bin/sh
# Compile LibTesseraNative to object code for the three kernel targets as
# Embedded Swift with allocation forbidden: the profile a native Tarwin
# program's LibTessera is built in. A construct that would allocate, need the
# runtime or need an existential fails the compile.
#
#   check-embedded.sh [aarch64|x64|rv64 ...]
set -eu
tests=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$tests/embedded.sh"
[ $# -gt 0 ] || set -- aarch64 x64 rv64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
for arch in "$@"; do
    target_of "$arch"
    dir="$work/$arch"
    mkdir -p "$dir"
    build_library_modules
    # A generic method is only checked where it is specialised, so the
    # objects are built from a copy in which every method of the surface is
    # declared for the gate a native image has. Each method is then compiled
    # to machine code under the profile, called from somewhere or not.
    mkdir -p "$dir/native"
    for source in $(library_sources libtessera/Sources/LibTesseraNative); do
        sed -e 's/^extension LibTessera {$/extension LibTessera where G == NativeHardwareGate {/' \
            -e 's/<G: NativeGate, /</' -e 's/<G: NativeGate>(/(/' \
            "$source" >"$dir/native/${source##*/}"
    done
    {
        printf 'import LibTesseraTarwin\npublic typealias G = NativeHardwareGate\n'
        # Generic `ThreadTrace` bodies are not necessarily emitted without a
        # specialization. This copy-only root makes the thread-token read an
        # object-level fact the link check below can require.
        printf 'public func libtesseraEmbeddedThreadTokenCompileCheck() -> UInt64 { currentArchitecturalThreadToken() }\n'
    } >"$dir/native/NativeImageGate.swift"
    grep -l 'where G == NativeHardwareGate' "$dir/native"/*.swift >/dev/null
    compile -D TARWIN_NATIVE_IMAGE -module-name LibTesseraNative -c "$dir/native"/*.swift \
        -o "$dir/LibTesseraNative.o"
    # The counter read is the one piece that is not Swift: it assembles for
    # the target to exactly one counter instruction, defines the symbol the
    # library leaves undefined, and the two link.
    # shellcheck disable=SC2086
    libtessera_compile "$clang" -target "$target" $asmflags \
        -c "$tarwin/libtessera/Sources/LibTesseraCounter/counter.S" -o "$dir/counter.o"
    case $arch in
        aarch64) instruction='mrs[[:space:]]+x0, CNTVCT_EL0' ;;
        x64) instruction='rdtsc' ;;
        rv64) instruction='rdtime[[:space:]]+a0' ;;
    esac
    test "$(libtessera_compile "$objdump" -d "$dir/counter.o" | grep -Eic "[[:space:]]$instruction\$")" = 1
    libtessera_compile "$nm" -u "$dir/LibTesseraNative.o" | grep -Eq ' U libtessera_tarwin_counter$'
    libtessera_compile "$nm" -u "$dir/LibTesseraNative.o" | grep -Eq ' U libtessera_tarwin_thread_pointer$'
    libtessera_compile "$lld" -r "$dir/LibTesseraNative.o" "$dir/counter.o" -o "$dir/linked.o"
    libtessera_compile "$nm" "$dir/linked.o" | grep -Eq ' T libtessera_tarwin_counter$'
    libtessera_compile "$nm" "$dir/linked.o" | grep -Eq ' T libtessera_tarwin_thread_pointer$'
    echo "LibTesseraNative: $target compiles as Embedded Swift without allocation"
done
