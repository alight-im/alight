#!/bin/sh
# Check that every code address an rv64 tarboot image stores names a landing
# pad (decision BO-079).
#
#   landing-pads.sh <image.elf> <flat image>
#
# The image is linked at zero and relocated by its own entry, so each stored
# address is the addend of one R_RISCV_RELATIVE record in `.rela.dyn`, and
# the flat image holds both the records and the instruction at that offset.
# A stored address inside `.text` has to be 4-byte aligned and hold `lpad 0`
# (auipc zero, 0): on a hart that enforces landing pads in supervisor mode
# an indirect call or jump to anything else is a software-check exception.
# Exit status 0 only when all do; the others are listed. Needs llvm-objdump
# on PATH.
set -eu
elf=${1:?usage: landing-pads.sh <image.elf> <flat image>}
flat=${2:?usage: landing-pads.sh <image.elf> <flat image>}
command -v llvm-objdump >/dev/null || { echo "landing-pads.sh: llvm-objdump not on PATH" >&2; exit 2; }
sections=$(llvm-objdump -h "$elf")
span=$(printf '%s\n' "$sections" | awk '$2 == ".text" { print $3, $4 }')
[ -n "$span" ] || { echo "landing-pads.sh: $elf has no .text" >&2; exit 2; }
size=$((0x${span% *})) base=$((0x${span#* }))
records=$(printf '%s\n' "$sections" | awk '$2 == ".rela.dyn" { print $3, $4 }')
[ -n "$records" ] || { echo "landing-pads.sh: $elf has no .rela.dyn" >&2; exit 2; }
record_size=$((0x${records% *})) record_base=$((0x${records#* }))
{
  # Elf64_Rela: offset, info, addend, eight bytes each, least significant first.
  od -An -v -tx1 -w24 -j "$record_base" -N "$record_size" "$flat" | sed 's/^ */record /'
  od -An -v -tx1 -w4 -j "$base" -N "$size" "$flat" | sed 's/^ */word /'
} | awk -v base="$base" -v size="$size" '
  function number(hex,    i, value) {
    value = 0
    for (i = 1; i <= length(hex); i++) value = value * 16 + index("0123456789abcdef", tolower(substr(hex, i, 1))) - 1
    return value
  }
  $1 == "record" {
    if (NF != 25) { print "landing-pads.sh: .rela.dyn is not whole records"; broken = 1; next }
    info = ""; addend = ""
    for (i = 17; i >= 10; i--) info = info $i
    for (i = 25; i >= 18; i--) addend = addend $i
    if (number(info) == 3) { at = number(addend); if (at >= base && at < base + size) targets[at] = 1 }
    next
  }
  $1 == "word" { words[base + 4 * count++] = $2 $3 $4 $5 }
  END {
    bad = broken; checked = 0
    for (at in targets) {
      checked++
      if (at % 4 != 0 || words[at] != "17000000") { printf "landing-pads.sh: stored code address 0x%x is no landing pad\n", at; bad++ }
    }
    if (bad) exit 1
    printf "landing-pads.sh: %d stored code addresses, each a landing pad\n", checked
  }' >&2
