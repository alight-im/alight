# Sourced by the scripts here. Sets `swiftc` to the swift.org toolchain's
# compiler and `bin` to the directory its clang and LLD sit in.
# `EMBEDDED_SWIFTC` names the compiler; otherwise the swiftc on PATH is asked
# where its toolchain is (a toolchain manager's swiftc is a proxy).
if [[ -n ${EMBEDDED_SWIFTC:-} ]]; then
    swiftc=$EMBEDDED_SWIFTC
else
    swiftc=$(command -v swiftc) || { echo "no swiftc on PATH; set EMBEDDED_SWIFTC" >&2; exit 2; }
    resources=$("$swiftc" -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')
    if [[ -x $resources/../../bin/swiftc ]]; then
        swiftc=$(CDPATH= cd -- "$resources/../../bin" && pwd)/swiftc
    fi
fi
bin=$(dirname -- "$swiftc")
nicecmd=$(command -v nice || true)
run() { if [[ -n $nicecmd ]]; then "$nicecmd" -n 10 "$@"; else "$@"; fi; }
# Refuse a QEMU below the machine the harness documents. A boundary measured
# on an older emulator can be the emulator's missing device or processor, not
# the implementation's.
require_qemu() {  # <qemu binary>
    local qemu=$1 line major minor
    line=$("$qemu" --version 2>/dev/null | head -n 1)
    if [[ ! $line =~ QEMU[[:space:]]emulator[[:space:]]version[[:space:]]([0-9]+)\.([0-9]+) ]]; then
        echo "$qemu does not report a QEMU version" >&2
        exit 2
    fi
    major=${BASH_REMATCH[1]} minor=${BASH_REMATCH[2]}
    if ((major < 8 || (major == 8 && minor < 1))); then
        echo "$qemu is QEMU $major.$minor; Tarwin end-to-end boot validation needs 8.1 or later" >&2
        exit 2
    fi
}
# Run the compiler. One that a signal ended (a crash, or the source's file
# system going away under it) has said nothing about the source: it is run
# once more, and its second ending stands.
compile() {
    local code=0
    run "$swiftc" "$@" || code=$?
    if ((code >= 128)); then
        echo "the compiler was ended by signal $((code - 128)); compiling again" >&2
        code=0
        run "$swiftc" "$@" || code=$?
    fi
    return $code
}
