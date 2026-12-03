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
    printf 'import LibTesseraTarwin\npublic typealias G = NativeHardwareGate\n' >"$dir/native/NativeImageGate.swift"
    grep -l 'where G == NativeHardwareGate' "$dir/native"/*.swift >/dev/null
    compile -D TARWIN_NATIVE_IMAGE -module-name LibTesseraNative -c "$dir/native"/*.swift \
        -o "$dir/LibTesseraNative.o"
    echo "LibTesseraNative: $target compiles as Embedded Swift without allocation"
done
