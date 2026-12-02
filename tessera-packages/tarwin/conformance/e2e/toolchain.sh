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
