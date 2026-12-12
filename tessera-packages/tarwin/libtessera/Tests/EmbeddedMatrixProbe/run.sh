#!/bin/sh
# Prove the embedded-compile gate's matrix behavior without real compiler
# jobs. A miniature source tree exercises the production scripts while fake
# toolchain commands fail exact target:module rows on demand. The evidence is
# behavioral: a compile failure must not suppress later modules or targets,
# the final report must name exact rows, and an empty-source preflight failure
# must skip only that target's source matrix and remain missing-equipment
# evidence.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
real_tests=$(CDPATH= cd -- "$here/.." && pwd)
real_conformance=$(CDPATH= cd -- "$real_tests/../../conformance" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

repo=$out/repo
tarwin=$repo/tarwin
tests=$tarwin/libtessera/Tests
native=$repo/libtessera/app/Backend/Tarwin
mkdir -p "$tests" "$tarwin/conformance" "$native/ring-backend/Sources/LibTesseraPortRings" \
    "$native/random-backend/Sources/LibTesseraRandom"
cp "$real_tests/check-embedded.sh" "$real_tests/compile-queue.sh" "$real_tests/embedded.sh" "$tests/"
cp "$real_conformance/swiftq.sh" "$tarwin/conformance/swiftq.sh"
: >"$native/Package.swift"
: >"$native/CallNumbers.swift"
: >"$native/NativeHardwareGate.swift"
: >"$native/ring-backend/Sources/LibTesseraPortRings/Rings.swift"
: >"$native/random-backend/Sources/LibTesseraRandom/Random.swift"

for spec in \
    tarwin-syscall/Sources/TarwinABI/ABI.swift \
    tarwin-time/Sources/TarwinTime/Time.swift \
    tarwin-security/random/Sources/TarwinRandomCore/RandomCore.swift \
    tarwin-ipc/Sources/TarwinIPC/IPC.swift \
    libtessera/Sources/LibTesseraNative/Native.swift; do
    mkdir -p "$(dirname "$tarwin/$spec")"
    : >"$tarwin/$spec"
done
cat >"$tarwin/libtessera/Sources/LibTesseraNative/Native.swift" <<'EOF'
extension LibTessera {
}
EOF
mkdir -p "$tarwin/libtessera/Sources/LibTesseraCounter"
: >"$tarwin/libtessera/Sources/LibTesseraCounter/counter.S"

fakebin=$out/bin
mkdir -p "$fakebin"
compile_log=$out/swiftc-rows
: >"$compile_log"

cat >"$fakebin/swiftc" <<'EOF'
#!/bin/sh
target=
module=
emit_module=
output=
while [ $# -gt 0 ]; do
    case $1 in
        -target) target=$2; shift ;;
        -module-name) module=$2; shift ;;
        -emit-module-path) emit_module=$2; shift ;;
        -o) output=$2; shift ;;
    esac
    shift
done
echo "$target:$module" >>"$FAKE_COMPILE_LOG"
case " ${FAIL_COMPILE_ROWS:-} " in
    *" $target:$module "*) exit 1 ;;
esac
[ -z "$emit_module" ] || : >"$emit_module"
[ -z "$output" ] || : >"$output"
exit 0
EOF

cat >"$fakebin/clang" <<'EOF'
#!/bin/sh
output=
while [ $# -gt 0 ]; do
    [ "$1" != -o ] || output=$2
    shift
done
[ -z "$output" ] || : >"$output"
exit 0
EOF

cat >"$fakebin/ld.lld" <<'EOF'
#!/bin/sh
output=
while [ $# -gt 0 ]; do
    [ "$1" != -o ] || output=$2
    shift
done
[ -z "$output" ] || : >"$output"
exit 0
EOF

cat >"$fakebin/llvm-objdump" <<'EOF'
#!/bin/sh
if [ "${FAKE_COUNTER_ORDER:-yes}" = no ]; then
    printf '%s\n' \
        '0000000000000000 <libtessera_tarwin_counter>:' \
        '  lfence' \
        '  rdtsc' \
        '0000000000000040 <libtessera_tarwin_thread_pointer>:'
else
    printf '%s\n' \
        '0000000000000000 <libtessera_tarwin_counter>:' \
        '  dsb ishld' \
        '  isb' \
        '  mrs x0, CNTVCT_EL0' \
        '  isb' \
        '  lfence' \
        '  rdtsc' \
        '  lfence' \
        '  fence iorw, iorw' \
        '  rdtime a0' \
        '  fence iorw, iorw' \
        '0000000000000040 <libtessera_tarwin_thread_pointer>:'
fi
EOF

cat >"$fakebin/llvm-nm" <<'EOF'
#!/bin/sh
if [ "${1:-}" = -u ]; then
    printf '%s\n' ' U libtessera_tarwin_counter' ' U libtessera_tarwin_thread_pointer'
else
    printf '%s\n' ' T libtessera_tarwin_counter' ' T libtessera_tarwin_thread_pointer'
fi
EOF

cat >"$fakebin/llvm-objcopy" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$fakebin/swiftc" "$fakebin/clang" "$fakebin/ld.lld" \
    "$fakebin/llvm-objdump" "$fakebin/llvm-nm" "$fakebin/llvm-objcopy"

run_check() {
    set +e
    SWIFTQ_HELD=yes PATH="$fakebin:/usr/bin:/bin" \
        FAKE_COMPILE_LOG="$compile_log" FAIL_COMPILE_ROWS="$FAIL_COMPILE_ROWS" \
        FAKE_COUNTER_ORDER="${FAKE_COUNTER_ORDER:-yes}" \
        sh "$tests/check-embedded.sh" "$@" >"$out/check.out" 2>"$out/check.err"
    status=$?
    set -e
}

compile_rows() {
    grep -c "^COMPILE $1:" "$out/check.out" 2>/dev/null || true
}

fail_probe() {
    echo "LibTessera embedded matrix probe: $1" >&2
    echo "--- stdout ---" >&2
    cat "$out/check.out" >&2
    echo "--- stderr ---" >&2
    cat "$out/check.err" >&2
    exit 1
}

# The positive matrix has eight library module rows plus the specialised
# LibTesseraNative object row for each target.
: >"$compile_log"
FAIL_COMPILE_ROWS=
run_check aarch64 x64 rv64
[ "$status" -eq 0 ] || fail_probe "the fake positive matrix exited $status"
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    [ "$(compile_rows "$target")" -eq 9 ] || fail_probe "$target did not attempt all nine compile rows"
    grep -F "LibTesseraNative: $target compiles as Embedded Swift without allocation" "$out/check.out" >/dev/null ||
        fail_probe "$target did not report success"
done

# Fail one ordinary dependency row on aarch64 and the final native row on x64.
# Every module is still attempted on both targets, and rv64 remains a complete
# independent matrix. The final diagnostic carries the exact rows.
: >"$compile_log"
FAIL_COMPILE_ROWS='aarch64-none-none-elf:TarwinTime x86_64-unknown-none-elf:LibTesseraNative'
run_check aarch64 x64 rv64
[ "$status" -eq 1 ] || fail_probe "injected compile failures exited $status, not 1"
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    [ "$(compile_rows "$target")" -eq 9 ] || fail_probe "$target did not continue its compile matrix"
done
grep -F 'aarch64-none-none-elf:TarwinTime' "$out/check.err" >/dev/null ||
    fail_probe 'the exact aarch64 TarwinTime row was not reported'
grep -F 'x86_64-unknown-none-elf:LibTesseraNative' "$out/check.err" >/dev/null ||
    fail_probe 'the exact x64 LibTesseraNative row was not reported'
if grep -F 'LibTesseraNative: aarch64-none-none-elf compiles' "$out/check.out" >/dev/null; then
    fail_probe 'aarch64 reported success beside a failed module row'
fi
grep -F 'LibTesseraNative: riscv64-none-none-eabi compiles' "$out/check.out" >/dev/null ||
    fail_probe 'independent rv64 success was not reported'
if grep -F 'riscv64-none-none-eabi:' "$out/check.err" >/dev/null; then
    fail_probe 'an independent rv64 row was reported as a failure'
fi

# A preflight failure is toolchain evidence. It suppresses only that target's
# source matrix, still runs the following target, and exits as unavailable
# equipment rather than as a LibTessera compile failure.
: >"$compile_log"
FAIL_COMPILE_ROWS='x86_64-unknown-none-elf:LibTesseraEmbeddedPreflight'
run_check aarch64 x64 rv64
[ "$status" -eq 2 ] || fail_probe "an injected preflight failure exited $status, not 2"
[ "$(compile_rows aarch64-none-none-elf)" -eq 9 ] ||
    fail_probe 'aarch64 did not attempt its complete matrix before the x64 preflight failure'
[ "$(compile_rows x86_64-unknown-none-elf)" -eq 0 ] ||
    fail_probe 'x64 source rows ran after their preflight failure'
[ "$(compile_rows riscv64-none-none-eabi)" -eq 9 ] ||
    fail_probe 'rv64 did not attempt its complete matrix after the x64 preflight failure'
grep -F 'LibTessera Embedded Swift preflight FAILED for: x86_64-unknown-none-elf:embedded-preflight' \
    "$out/check.err" >/dev/null || fail_probe 'the exact preflight row was not reported'

# When another target both passes preflight and exposes a source regression,
# that implementation evidence wins over unavailable equipment elsewhere. Both
# exact row classes remain in the diagnostic.
: >"$compile_log"
FAIL_COMPILE_ROWS='x86_64-unknown-none-elf:LibTesseraEmbeddedPreflight riscv64-none-none-eabi:TarwinIPC'
run_check aarch64 x64 rv64
[ "$status" -eq 1 ] || fail_probe "mixed preflight and compile failures exited $status, not 1"
[ "$(compile_rows riscv64-none-none-eabi)" -eq 9 ] ||
    fail_probe 'rv64 did not attempt its complete matrix in the mixed-failure run'
grep -F 'x86_64-unknown-none-elf:embedded-preflight' "$out/check.err" >/dev/null ||
    fail_probe 'the mixed run did not report the preflight row'
grep -F 'riscv64-none-none-eabi:TarwinIPC' "$out/check.err" >/dev/null ||
    fail_probe 'the mixed run did not report the implementation row'

# A counter object can contain exactly one counter instruction and still be
# wrong when the trailing ordering barrier is missing. The gate must reject
# that object as the target's exact LibTesseraCounter row, not accept it as
# embedded evidence or confuse it with a Swift compile row.
: >"$compile_log"
FAIL_COMPILE_ROWS=
FAKE_COUNTER_ORDER=no run_check x64
FAKE_COUNTER_ORDER=yes
[ "$status" -eq 1 ] || fail_probe "a missing counter-ordering barrier exited $status, not 1"
grep -F 'x86_64-unknown-none-elf:LibTesseraCounter' "$out/check.err" >/dev/null ||
    fail_probe 'the missing counter-ordering barrier was not reported as LibTesseraCounter'
if grep -F 'LibTesseraNative: x86_64-unknown-none-elf compiles' "$out/check.out" >/dev/null; then
    fail_probe 'x64 reported success beside a missing counter-ordering barrier'
fi

echo "LibTessera embedded matrix: target:module rows, independent targets, preflight classification and counter ordering passed"
