#!/bin/sh
# Prove the rv64 compile-queue boundary without running real compiler jobs:
# fake toolchain commands stand in for clang, swiftc, the linker and object
# tools, while a fake swiftq records every admission it receives. The shims
# under test must route each compile-pipeline invocation through that queue,
# must not probe the compiler again in a build child that inherited the
# driver's selected toolchain, and must not nest another queue admission when
# the whole script already runs inside one.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
fakebin=$out/bin
mkdir -p "$fakebin" "$out/tmpdir"
log=$out/log
: >"$log"

cat >"$fakebin/swiftq" <<EOF
#!/bin/sh
echo "QUEUE:\$*" >>"$log"
[ "\$1" = run ] || exit 2
shift
exec "\$@"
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
unset RV64_CLANG RV64_COMPILE_REAL_CLANG RV64_COMPILE_REAL_SWIFT
unset RV64_COMPILE_REAL_SWIFTC RV64_COMPILE_REAL_LD_LLD
unset RV64_COMPILE_REAL_LLVM_NM RV64_COMPILE_REAL_LLVM_OBJDUMP
unset RV64_COMPILE_REAL_LLVM_OBJCOPY TARWIN_SCRIPT_QUEUE SWIFTQ_HELD TARWIN_SWIFTQ
unset TARWIN_EMBEDDED_TOOLCHAIN_CLANG TARWIN_EMBEDDED_TOOLCHAIN_SWIFT
unset TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY
unset EMBEDDED_SWIFTC EMBEDDED_LLD SWIFTC
export RV64_TEST_DIR=$here

# Toolchain selection itself is compile work, so the capability probe is the
# first admission; the explicit assemble, link and object-inspection commands
# are the other three.
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path sh -c '
  . "$RV64_TEST_DIR/rv64-clang.sh"
  "$clang" -c probe.s -o probe.o
  ld.lld probe.o -o probe.elf
  llvm-nm probe.o >/dev/null
'
[ "$(queue_count)" -eq 4 ] || {
  echo "rv64 compile queue: direct probe commands were not each admitted" >&2
  cat "$log" >&2
  exit 1
}

# The platform harness's explicit Embedded toolchain wins over the host
# compiler shims. The paths need not exist here: the queue record is the
# evidence that compile work would invoke exactly those tools.
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path \
  TARWIN_EMBEDDED_TOOLCHAIN_CLANG=/harness/clang \
  TARWIN_EMBEDDED_TOOLCHAIN_SWIFT=/harness/swift \
  TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC=/harness/swiftc \
  TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD=/harness/ld.lld \
  TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP=/harness/llvm-objdump \
  sh -c '
    . "$RV64_TEST_DIR/rv64-clang.sh"
    swiftc --version >/dev/null 2>&1 || true
    ld.lld --version >/dev/null 2>&1 || true
    llvm-objdump --version >/dev/null 2>&1 || true
  '
grep -F 'QUEUE:run /harness/swiftc --version' "$log" >/dev/null || {
  echo "rv64 compile queue: harness swiftc was not preserved" >&2
  cat "$log" >&2
  exit 1
}
grep -F 'QUEUE:run /harness/ld.lld --version' "$log" >/dev/null || {
  echo "rv64 compile queue: harness ld.lld was not preserved" >&2
  cat "$log" >&2
  exit 1
}
grep -F 'QUEUE:run /harness/llvm-objdump --version' "$log" >/dev/null || {
  echo "rv64 compile queue: harness llvm-objdump was not preserved" >&2
  cat "$log" >&2
  exit 1
}
[ "$(queue_count)" -eq 3 ] || {
  echo "rv64 compile queue: explicit harness clang was probed again" >&2
  cat "$log" >&2
  exit 1
}

# Outside the platform harness, EMBEDDED_SWIFTC supplies the compiler and its
# sibling ld.lld rather than accidental host tools. RV64_CLANG is explicit
# here so the two queue admissions are exactly the tool invocations under test.
embedded_bin=$out/embedded-bin
mkdir "$embedded_bin"
for tool in swiftc ld.lld; do
  printf '%s\n' '#!/bin/sh' 'exit 0' >"$embedded_bin/$tool"
  chmod +x "$embedded_bin/$tool"
done
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path \
  RV64_CLANG="$fakebin/clang" EMBEDDED_SWIFTC="$embedded_bin/swiftc" \
  sh -c '
    . "$RV64_TEST_DIR/rv64-clang.sh"
    swiftc --version >/dev/null 2>&1 || true
    ld.lld --version >/dev/null 2>&1 || true
  '
grep -F "QUEUE:run $embedded_bin/swiftc --version" "$log" >/dev/null || {
  echo "rv64 compile queue: EMBEDDED_SWIFTC was not preserved" >&2
  cat "$log" >&2
  exit 1
}
grep -F "QUEUE:run $embedded_bin/ld.lld --version" "$log" >/dev/null || {
  echo "rv64 compile queue: the Embedded compiler's sibling ld.lld was not preserved" >&2
  cat "$log" >&2
  exit 1
}
[ "$(queue_count)" -eq 2 ] || {
  echo "rv64 compile queue: explicit rv64 clang was probed again" >&2
  cat "$log" >&2
  exit 1
}

# A build child inherits both the shim path and the real tool identities. It
# must use the inherited clang rather than resolving back through the shim or
# spending another queue admission on the capability probe. The two lines are
# the driver's capability probe and the child's compile.
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path sh -c '
  . "$RV64_TEST_DIR/rv64-clang.sh"
  sh -c '\''. "$RV64_TEST_DIR/rv64-clang.sh"; "$clang" -c child.s -o child.o'\''
'
[ "$(queue_count)" -eq 2 ] || {
  echo "rv64 compile queue: child toolchain selection did not reuse the real compiler" >&2
  cat "$log" >&2
  exit 1
}

# A compile-only gate already admitted as one job must keep its compiler work
# inside that admission rather than nesting queue waits.
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path TARWIN_SCRIPT_QUEUE=yes sh -c '
  . "$RV64_TEST_DIR/rv64-clang.sh"
  "$clang" -c outer.s -o outer.o
'
[ "$(queue_count)" -eq 0 ] || {
  echo "rv64 compile queue: a queued script nested further queue admissions" >&2
  cat "$log" >&2
  exit 1
}

# The freestanding Embedded Swift gate submits its three module compiles
# individually when no outer admission covers them.
: >"$log"
TMPDIR="$out/tmpdir" PATH=$test_path sh "$here/check-embedded.sh" >/dev/null
[ "$(queue_count)" -eq 3 ] || {
  echo "rv64 compile queue: Embedded Swift module compiles were not admitted" >&2
  cat "$log" >&2
  exit 1
}

# Without an outer admission there is no silent unqueued fallback.
mkdir "$out/no-queue-bin"
for tool in clang swift swiftc ld.lld llvm-nm llvm-objdump llvm-objcopy; do
  cp "$fakebin/$tool" "$out/no-queue-bin/$tool"
done
if TMPDIR="$out/tmpdir" PATH="$out/no-queue-bin:/usr/bin:/bin" sh -c \
  '. "$RV64_TEST_DIR/rv64-clang.sh"' >"$out/missing.out" 2>"$out/missing.err"; then
  echo "rv64 compile queue: missing swiftq silently enabled unqueued compiles" >&2
  exit 1
fi
grep -F 'swiftq is required' "$out/missing.err" >/dev/null

echo "rv64 compile queue: toolchain probes, compile-pipeline shims, child reuse and outer-admission behavior passed"
