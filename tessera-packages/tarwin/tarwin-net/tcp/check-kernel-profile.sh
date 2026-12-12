#!/bin/sh
# Compile TarwinTCP as Embedded Swift with allocation disabled, for aarch64,
# x64 and rv64. The fixed core files named below are also held textually to
# the collection/string ban. Hosted adapter files compile too because SwiftPM
# and the target image include every file in the module; they must disappear
# under `hasFeature(Embedded)` rather than make the module allocate.
#
#   check-kernel-profile.sh        (SWIFTC overrides swiftc found on PATH;
#                                   TARGETS narrows the target triples)
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
swiftc=${SWIFTC:-swiftc}
command -v "$swiftc" > /dev/null || { echo "check-kernel-profile: $swiftc not found on PATH" >&2; exit 2; }
files="AccurateEcn Congestion Connection FastOpen FlowControl Listener Retransmission Sequence Sha256 Wire"
set --
for file in $files; do set -- "$@" "$here/Sources/TarwinTCP/$file.swift"; done
# A parameter or property of array, dictionary or set type compiles without
# allocating yet still makes the caller allocate; a converted file has none.
status=0
for file in "$@"; do
  if grep -nE '\[[A-Z][A-Za-z0-9]*( *: *[A-Z][A-Za-z0-9]*)?\]|\b(Array|ArraySlice|ContiguousArray|Dictionary|Set)\b|\bclass\b' "$file" \
    | grep -vE '^[0-9]+: *//'; then
    echo "check-kernel-profile: $file uses a collection or class type" >&2
    status=1
  fi
  # Assertion messages are ordinary Strings whose construction machinery is
  # instantiated before dead-code elimination even when the trap itself is
  # unreachable. The profile therefore spells no string literal at all;
  # precondition still reports file and line when an owner invariant breaks.
  if grep -n '"' "$file" | grep -vE '^[0-9]+: *//'; then
    echo "check-kernel-profile: $file uses string machinery" >&2
    status=1
  fi
done
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
for target in ${TARGETS:-aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi}; do
  dir="$out/$target"
  mkdir "$dir"
  echo "COMPILE $target:TarwinTCP kernel profile"
  if ! nice -n 10 "$swiftc" -target "$target" -wmo -O -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -module-name TarwinTCP -c "$here"/Sources/TarwinTCP/*.swift \
    -o "$dir/TarwinTCP.o"; then
    status=1
  fi
done
exit $status
