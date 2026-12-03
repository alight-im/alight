#!/bin/sh
# Tarwin section 8.1 rule 2 on a linked kernel: everything outside the
# floating-point bracket is compiled for general-purpose registers only, so
# no instruction of the image may name a floating-point or vector register
# except inside the entry-assembly routines that save, restore or clear that
# state. Those routines are listed, one symbol per line, in
# `Sources/TarwinArchX64Asm/floating-point.symbols`; a listed symbol the
# image defines but that touches no such state fails too, so the list
# cannot keep an exemption nothing needs.
#
# The application-processor trampoline is 16-bit and 32-bit code, which read
# as 64-bit instructions is noise; its symbols are listed with their mode in
# `Sources/TarwinArchX64Asm/legacy-mode.symbols` and are read in that mode,
# where nothing is exempt.
#
#   check-image-general-registers.sh <linked x64 ELF> [symbol list [mode list]]
#
# `tests/check-kernel-profile.sh` holds this package's own object to the
# rule; this is the same reading of the whole link, where every package's
# code and the compiler's outlined helpers are present.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -ge 1 ] || { echo "usage: check-image-general-registers.sh <elf> [symbol list]" >&2; exit 2; }
image=$1
allowed=${2:-$here/../Sources/TarwinArchX64Asm/floating-point.symbols}
objdump=$(command -v -- "${OBJDUMP:-llvm-objdump}") || { echo "llvm-objdump is required on PATH" >&2; exit 2; }
[ -r "$image" ] || { echo "cannot read $image" >&2; exit 2; }
modes=${3:-$here/../Sources/TarwinArchX64Asm/legacy-mode.symbols}
[ -r "$allowed" ] || { echo "cannot read $allowed" >&2; exit 2; }
[ -r "$modes" ] || { echo "cannot read $modes" >&2; exit 2; }


program='
BEGIN {
    while ((getline line < allowed) > 0) {
        sub(/#.*/, "", line); gsub(/[ \t]/, "", line)
        if (line != "") listed[line] = 1
    }
    if (modes != "") while ((getline line < modes) > 0) {
        sub(/#.*/, "", line)
        if (split(line, field, " ") == 2) legacy[field[1]] = 1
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
(symbol in legacy) { next }
NF >= 2 {
    mnemonic = $2; gsub(/[ ]+$/, "", mnemonic)
    operands = $3; gsub(/<[^>]*>/, "", operands)
    # xmm, ymm, zmm: SSE and AVX; mm, st: MMX and x87; k: AVX-512 masks;
    # tmm: AMX tiles. The x87, MXCSR and XSAVE-family instructions touch the
    # same thread state without naming a register. (XCR0 and the XSS
    # register are not that state: they hold no data of a thread.)
    if (operands ~ /%([xyz]mm[0-9]+|mm[0-7]|tmm[0-7]|st(\([0-7]\))?|k[0-7])([ ,)}]|$)/ \
        || mnemonic ~ /^(f[a-z0-9]+|xsave[a-z0-9]*|xrstor[a-z0-9]*|v?ldmxcsr|v?stmxcsr|emms|ldtilecfg|sttilecfg|tilerelease)$/) {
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
"$objdump" -d --no-show-raw-insn "$image" | awk -F'\t' -v allowed="$allowed" -v modes="$modes" "$program"
# The trampoline, each part in the mode it runs in. A symbol the image does
# not define is not looked for (a kernel without the trampoline has none).
for mode in 16 32; do
    case $mode in 16) triple=i386-unknown-elf-code16 ;; *) triple=i386-unknown-elf ;; esac
    for symbol in $(awk -v mode="$mode" '{ sub(/#.*/, "") } NF == 2 && $2 == mode { print $1 }' "$modes"); do
        "$objdump" -t "$image" | awk -v name="$symbol" '$NF == name { found = 1 } END { exit !found }' || continue
        "$objdump" -d --no-show-raw-insn --triple="$triple" --disassemble-symbols="$symbol" "$image" \
            | awk -F'\t' -v allowed=/dev/null -v modes= "$program" >/dev/null
    done
done
