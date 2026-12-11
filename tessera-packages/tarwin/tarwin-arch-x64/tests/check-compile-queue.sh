#!/bin/sh
# Prove the x64 compile-queue boundary without running real compiler jobs:
# fake toolchain commands stand in for clang, swiftc, the linker and object
# tools, while a fake swiftq records every admission it receives. The helper
# under test must route each compile-pipeline invocation through that queue,
# preserve the platform harness's explicit toolchain identities and not nest
# another queue admission when the whole script already runs inside one.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
fakebin=$out/bin
mkdir -p "$fakebin"
log=$out/log
: >"$log"

cat >"$fakebin/swiftq" <<EOF
#!/bin/sh
echo "QUEUE:\$*" >>"$log"
[ "\$1" = run ] || exit 2
exit 0
EOF
chmod +x "$fakebin/swiftq"
for tool in clang swift swiftc ld.lld llvm-nm llvm-objdump llvm-objcopy; do
  printf '%s\n' '#!/bin/sh' 'exit 0' >"$fakebin/$tool"
  chmod +x "$fakebin/$tool"
done

queue_count() {
  grep -c '^QUEUE:run ' "$log" 2>/dev/null || true
}

test_path=$fakebin:/usr/bin:/bin
unset TARWIN_SCRIPT_QUEUE SWIFTQ_HELD TARWIN_SWIFTQ
unset TARWIN_EMBEDDED_TOOLCHAIN_CLANG TARWIN_EMBEDDED_TOOLCHAIN_SWIFT
unset TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY
unset EMBEDDED_SWIFTC EMBEDDED_LLD SWIFTC
export X64_TEST_DIR=$here

# Assembler, compiler, linker and object-inspection invocations are each
# compile-pipeline work and therefore each one is admitted separately.
: >"$log"
PATH=$test_path sh -c '
  . "$X64_TEST_DIR/compile-queue.sh"
  x64_swiftq_compile clang -c probe.s -o probe.o
  x64_swiftq_compile swiftc -c probe.swift -o probe-swift.o
  x64_swiftq_compile ld.lld probe.o -o probe.elf
  x64_swiftq_compile llvm-objdump -d probe.o
'
[ "$(queue_count)" -eq 4 ] || {
  echo "x64 compile queue: compile-pipeline commands were not each admitted" >&2
  cat "$log" >&2
  exit 1
}

# The platform harness's explicit Embedded toolchain wins even when the
# invocation names the standard tool through a queue shim. The harness paths
# need not exist here: the queue record is the evidence that compile work
# would invoke exactly those tools rather than admit a shim a second time.
shimbin=$out/shim-bin
mkdir "$shimbin"
for tool in swift swiftc clang ld.lld llvm-nm llvm-objdump llvm-objcopy; do
  printf '%s\n' '#!/bin/sh' 'exit 0' >"$shimbin/$tool"
  chmod +x "$shimbin/$tool"
done
: >"$log"
PATH=$test_path \
  TARWIN_EMBEDDED_TOOLCHAIN_CLANG=/harness/clang \
  TARWIN_EMBEDDED_TOOLCHAIN_SWIFT=/harness/swift \
  TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC=/harness/swiftc \
  TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD=/harness/ld.lld \
  TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM=/harness/llvm-nm \
  TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY=/harness/llvm-objcopy \
  TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP=/harness/llvm-objdump \
  sh -c '
    . "$X64_TEST_DIR/compile-queue.sh"
    x64_swiftq_compile swiftc --version
    x64_swiftq_compile clang --version
    x64_swiftq_compile ld.lld --version
    x64_swiftq_compile llvm-nm --version
    x64_swiftq_compile llvm-objcopy --version
    x64_swiftq_compile llvm-objdump --version
  '
for tool in swiftc clang ld.lld llvm-nm llvm-objcopy llvm-objdump; do
  grep -F "QUEUE:run /harness/$tool --version" "$log" >/dev/null || {
    echo "x64 compile queue: harness $tool was not preserved" >&2
    cat "$log" >&2
    exit 1
  }
done
[ "$(queue_count)" -eq 6 ] || {
  echo "x64 compile queue: harness tool rewrite produced the wrong admissions" >&2
  cat "$log" >&2
  exit 1
}

# A script already admitted as one compile job keeps compiler work inside
# that admission rather than nesting another queue wait. Both markers the
# platform harness and a manual submission can supply have the same meaning.
for marker in TARWIN_SCRIPT_QUEUE SWIFTQ_HELD; do
  : >"$log"
  PATH=$test_path env "$marker=yes" sh -c '
    . "$X64_TEST_DIR/compile-queue.sh"
    x64_swiftq_compile clang -c outer.s -o outer.o
  '
  [ "$(queue_count)" -eq 0 ] || {
    echo "x64 compile queue: $marker nested a further queue admission" >&2
    cat "$log" >&2
    exit 1
  }
done

# TARWIN_SWIFTQ names a queue command that is not on PATH.
custom_queue=$out/custom-swiftq
cat >"$custom_queue" <<EOF
#!/bin/sh
echo "CUSTOM:\$*" >>"$log"
exit 0
EOF
chmod +x "$custom_queue"
: >"$log"
PATH=/usr/bin:/bin TARWIN_SWIFTQ="$custom_queue" sh -c '
  . "$X64_TEST_DIR/compile-queue.sh"
  x64_swiftq_compile ld.lld probe.o -o probe.elf
'
grep -F 'CUSTOM:run ld.lld probe.o -o probe.elf' "$log" >/dev/null || {
  echo "x64 compile queue: TARWIN_SWIFTQ was not honoured" >&2
  cat "$log" >&2
  exit 1
}

# The freestanding Embedded Swift gate submits its three module compiles
# individually when no outer admission covers them.
: >"$log"
PATH=$test_path sh "$here/check-embedded.sh" >/dev/null
[ "$(queue_count)" -eq 3 ] || {
  echo "x64 compile queue: Embedded Swift module compiles were not admitted" >&2
  cat "$log" >&2
  exit 1
}

# Without an outer admission there is no silent unqueued fallback.
mkdir "$out/no-queue-bin"
for tool in clang swift swiftc ld.lld llvm-nm llvm-objdump llvm-objcopy; do
  cp "$fakebin/$tool" "$out/no-queue-bin/$tool"
done
if PATH="$out/no-queue-bin:/usr/bin:/bin" sh -c \
  '. "$0"; x64_swiftq_compile clang -c probe.s -o probe.o' \
  "$here/compile-queue.sh" >"$out/missing.out" 2>"$out/missing.err"; then
  echo "x64 compile queue: missing swiftq silently enabled an unqueued compile" >&2
  exit 1
fi
grep -F 'swiftq is required' "$out/missing.err" >/dev/null

echo "x64 compile queue: compile admissions, harness toolchain identity, outer-admission behavior and missing-queue refusal passed"
