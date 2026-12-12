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
# SwiftPM builds and direct compiler runs are machine-wide queue work. `run`
# remains for emulators and already-built harness executables.
e2e_here=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
. "$e2e_here/../swiftq.sh"
# A long-running scenario that needs only part of the tree sets this array to
# the paths its build reads before calling `snapshot_scenario_exec`; empty is
# the whole end-to-end boot tree.
snapshot_paths=()
# Refuse a QEMU below the machine the harness documents. A boundary measured
# on an older emulator can be the emulator's missing device or processor, not
# the implementation's. The guest-image boots need QEMU 8.1; the composed
# kernel's machine needs 10.1 (its architecture features are `-cpu max`'s).
require_qemu() {  # <qemu binary> [minimum major] [minimum minor]
    local qemu=$1 need_major=${2:-8} need_minor=${3:-1} line major minor
    line=$("$qemu" --version 2>/dev/null | head -n 1)
    if [[ ! $line =~ QEMU[[:space:]]emulator[[:space:]]version[[:space:]]([0-9]+)\.([0-9]+) ]]; then
        echo "$qemu does not report a QEMU version" >&2
        exit 2
    fi
    major=${BASH_REMATCH[1]} minor=${BASH_REMATCH[2]}
    if ((major < need_major || (major == need_major && minor < need_minor))); then
        echo "$qemu is QEMU $major.$minor; Tarwin end-to-end boot validation needs $need_major.$need_minor or later" >&2
        exit 2
    fi
}
# tarboot's raw-payload machine needs the processor features its owner runner
# documents: QEMU 8.2 on aarch64, and 10.1 on rv64 for the RVA23 extensions.
require_tarboot_soc_qemu() {  # <qemu binary> <architecture>
    case "$2" in
        aarch64) require_qemu "$1" 8 2;;
        rv64) require_qemu "$1" 10 1;;
        *) require_qemu "$1";;
    esac
}
# Execute one long-running scenario script from the snapshot of the tree it
# validates. The caller passes the script's file name, its canonical output
# directory and the arguments the copy is to run with; `snapshot_paths` limits
# what the snapshot copies when the scenario's build does not need the whole
# boot tree. A copy re-entered with TARWIN_E2E_ORIGIN falls through;
# TARWIN_E2E_LIVE_TREE=1 is the operator's explicit escape for a tree already
# known to be stable.
snapshot_scenario_exec() {  # <script name> <output directory> <arguments for the copy>...
    local script=$1 output=$2 tools copy
    shift 2
    [[ ${TARWIN_E2E_LIVE_TREE:-0} != 1 && -z ${TARWIN_E2E_ORIGIN:-} ]] || return 0
    tools=${TARWIN_E2E_TOOLS:-$output/tools}
    mkdir -p "$tools"
    copy=$(bash "$here/snapshot-tree.sh" "$tools/tree" "${snapshot_paths[@]}") || exit 2
    TARWIN_E2E_ORIGIN=$here exec bash "$copy/$script" "$@"
}
# Run the compiler. One that a signal ended (a crash, or the source's file
# system going away under it) has said nothing about the source: it is run
# once more, and its second ending stands.
compile() {
    local code=0
    tarwin_conformance_compile "$swiftc" "$@" || code=$?
    if ((code >= 128)); then
        echo "the compiler was ended by signal $((code - 128)); compiling again" >&2
        code=0
        tarwin_conformance_compile "$swiftc" "$@" || code=$?
    fi
    return $code
}
# Run one compile-bearing foreign harness: a child script whose embedded
# compilation happens inside it rather than in SwiftPM. The whole harness is
# one machine-wide queue job so its compilation cannot bypass the shared
# build host's compile limit; `run` remains for emulators and boot-only
# children, which hold no queue slot while a machine executes.
runharness() {
    if [[ -n $nicecmd ]]; then
        tarwin_conformance_swiftq "$nicecmd" -n 10 "$@"
    else
        tarwin_conformance_swiftq "$@"
    fi
}
