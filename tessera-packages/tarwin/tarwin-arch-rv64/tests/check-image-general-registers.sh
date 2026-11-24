#!/bin/sh
# Tarwin section 8.1 rule 2 on a linked kernel: everything outside the
# floating-point bracket is compiled for general-purpose registers only, so
# no instruction of the image may name a floating-point or vector register
# except inside the entry-assembly routines that save, restore or clear that
# state. Those routines are listed, one symbol per line, in
# `Sources/TarwinArchRv64Asm/floating-point.symbols`; a listed symbol the
# image defines but that touches no such state fails too, so the list
# cannot keep an exemption nothing needs.
#
#   check-image-general-registers.sh <linked rv64 ELF> [symbol list]
#
# `tests/check-kernel-profile.sh` holds this package's own object to the
# rule; this is the same reading of the whole link, where every package's
# code and the compiler's outlined helpers are present.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -ge 1 ] || { echo "usage: check-image-general-registers.sh <elf> [symbol list]" >&2; exit 2; }
image=$1
allowed=${2:-$here/../Sources/TarwinArchRv64Asm/floating-point.symbols}
objdump=$(command -v -- "${OBJDUMP:-llvm-objdump}") || { echo "llvm-objdump is required on PATH" >&2; exit 2; }
[ -r "$image" ] || { echo "cannot read $image" >&2; exit 2; }
[ -r "$allowed" ] || { echo "cannot read $allowed" >&2; exit 2; }

"$objdump" -d --no-show-raw-insn "$image" | awk -F'\t' -v allowed="$allowed" '
BEGIN {
    while ((getline line < allowed) > 0) {
        sub(/#.*/, "", line); gsub(/[ \t]/, "", line)
        if (line != "") listed[line] = 1
    }
}
/^[0-9a-f]+ <[^>]*>:$/ {
    label = $0; sub(/^[0-9a-f]+ </, "", label); sub(/>:$/, "", label)
    # An assembler-local label kept in the symbol table is a place inside
    # the function before it, not a function.
    if (label ~ /^\.L/) next
    symbol = label
    defined[symbol] = 1
    next
}
NF >= 2 {
    mnemonic = $2; gsub(/[ ]+$/, "", mnemonic)
    operands = $3; gsub(/<[^>]*>/, "", operands)
    # ft, fs, fa (and their f0..f31 names): the F and D registers; v0..v31:
    # the vector registers. fcsr and the vector CSRs that hold thread
    # data (vstart, vxsat, vxrm, vcsr) are part of the same state, and so
    # is every instruction that sets the vector length and type.
    # (sstatus.FS and sstatus.VS are not: they hold no data of a thread.)
    if (operands ~ /(^|[ ,(])(f[tsa]?[0-9]+|v[0-9]+)([ ,).]|$)/ \
        || operands ~ /(^|[ ,])(fcsr|frm|fflags|vstart|vxsat|vxrm|vcsr)([ ,]|$)/ \
        || mnemonic ~ /^(f[rs](csr|rm|flags)i?|vset[a-z]*)$/) {
        if (!(symbol in uses) && !(symbol in listed)) printf "%s: %s %s\n", symbol, mnemonic, $3 > "/dev/stderr"
        uses[symbol]++
    }
}
END {
    status = 0
    for (symbol in uses) if (!(symbol in listed)) { strangers++; status = 1 }
    if (strangers) printf "%d function(s) outside the floating-point bracket name floating-point or vector registers\n", strangers > "/dev/stderr"
    for (symbol in listed) if ((symbol in defined) && !(symbol in uses)) {
        printf "%s is listed as floating-point code but names no such register\n", symbol > "/dev/stderr"
        status = 1
    }
    for (symbol in uses) if (symbol in listed) bracket++
    if (!status) printf "general-purpose registers only outside %d floating-point routine(s)\n", bracket
    exit status
}'
