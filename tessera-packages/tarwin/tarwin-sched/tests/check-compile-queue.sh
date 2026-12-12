#!/bin/sh
# Structural check for the scheduler package's compile-queue discipline:
# every assembler, compiler, linker, SwiftPM and object-tool invocation in
# the package's shell scripts goes through tarwin-sched/swiftq.sh, and every
# script using the helper sources it first. This is static validation; it
# compiles nothing.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
helper=$root/swiftq.sh

[ -f "$helper" ] || {
  echo "missing scheduler compile-queue helper" >&2
  exit 1
}

# A direct invocation starts a shell command word with one of these tools,
# optionally after the obsolete nice spelling, or invokes the toolchain
# variables bootstrap-stack.sh uses. Lines invoking tarwin_sched_compile do
# not match because their command word is the helper. Assignments and the
# regular-expression text of this script do not match either.
bad=$(grep -RinE \
  '^[[:space:]]*(nice[[:space:]]+-n[[:space:]]+[0-9]+[[:space:]]+)?(swiftc|swift|clang|ld\.lld|llvm-nm|llvm-objcopy|llvm-objdump)([[:space:]]|$)|^[[:space:]]*"\$(swiftc|clang)"[[:space:]]|^[[:space:]]*\$\((swiftc|swift|clang|ld\.lld|llvm-nm|llvm-objcopy|llvm-objdump)([[:space:]]|$)' \
  "$root" --include='*.sh' 2>/dev/null || true)
if [ -n "$bad" ]; then
  printf '%s\n' "$bad" >&2
  echo "scheduler shell scripts contain unqueued compile-pipeline invocations" >&2
  exit 1
fi

missing=$(mktemp)
trap 'rm -f "$missing"' EXIT HUP INT TERM
grep -RIl 'tarwin_sched_compile' "$root" --include='*.sh' 2>/dev/null | while IFS= read -r script; do
  [ "$script" = "$helper" ] && continue
  if ! grep -q 'swiftq\.sh' "$script"; then
    printf '%s\n' "$script" >>"$missing"
  fi
done
if [ -s "$missing" ]; then
  cat "$missing" >&2
  echo "scheduler shell scripts use the compile queue without sourcing it" >&2
  exit 1
fi

echo "scheduler compile-queue discipline holds"
