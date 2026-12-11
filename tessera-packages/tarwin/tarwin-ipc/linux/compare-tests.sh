#!/bin/sh
# Self-test of the round-trip verdict runner: fixture capture trees with
# exact positional decimal evidence are built in a temporary directory, and
# the compiled `compare` must answer pass, fail and no-evidence exactly as
# the gate of section 34.2 reads them. Run after editing compare.swift or
# the capture format:
#
#   sh compare-tests.sh
#
# Uses SWIFTC when set. Evidence generation shares the capture's canonical
# form with the writer: the nanoseconds line is derived from the intended
# picosecond value and then the printed microseconds field recomputed, so a
# fixture is never inconsistent in the direction the reader checks.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

cp "$here/compare.swift" "$out/main.swift"
"${SWIFTC:-swiftc}" -O -o "$out/compare" \
    "$package/Sources/TarwinIPCRoundTrip/RoundTrip.swift" \
    "$package/Sources/TarwinIPCRoundTrip/CaptureReading.swift" \
    "$out/main.swift"

fail=0

# capture <system> <key> <workload> <whole> <fraction> <trial>: write one
# canonical capture whose measured interval is whole.fraction microseconds.
capture() {
    system=$1 key=$2 workload=$3 whole=$4 fraction=$5 trial=$6
    rounds=200000
    value=$((whole * 1000000 + fraction))
    nanoseconds=$((value * rounds / 1000))
    actual=$((nanoseconds * 1000 / rounds))
    mkdir -p "$out/fix/$key"
    printf 'tarwin-ipc-round-trip\tv1\nsystem\t%s\nworkload\t%s\ncpu\t2\nbytes\t64\nwarmup\t10000\nrounds\t%s\nnanoseconds\t%s\nfailures\t0\nmicroseconds\t%s.%06d\n' \
        "$system" "$workload" "$rounds" "$nanoseconds" \
        $((actual / 1000000)) $((actual % 1000000)) \
        > "$out/fix/$key/$system-$trial.log"
}

series() { # <linux value> <tarwin value> in whole microseconds, all workloads
    for key in ipc.pipe ipc.unix-socket ipc.futex; do
        case $key in
            ipc.pipe) workload=pipe ;;
            ipc.unix-socket) workload=unix-socket ;;
            *) workload=futex ;;
        esac
        trial=1
        while [ "$trial" -le 10 ]; do
            capture linux "$key" "$workload" "$1" 0 "$trial"
            capture tarwin "$key" "$workload" "$2" 0 "$trial"
            trial=$((trial + 1))
        done
    done
}

expect() { # <expected line> <expected exit> <label>
    expected_line=$1 expected_exit=$2 label=$3
    set +e
    lines=$("$out/compare" "$out/fix" 2>&1)
    status=$?
    set -e
    if [ "$status" -ne "$expected_exit" ]; then
        echo "FAIL $label: exit $status, want $expected_exit" >&2
        fail=1
    fi
    if [ "$lines" != "$expected_line" ]; then
        echo "FAIL $label: verdicts" >&2
        echo "$lines" >&2
        fail=1
    fi
}

# Every budget faster on Tarwin: three passes, exit 0.
rm -rf "$out/fix"
series 500 400
expect 'ipc.pipe	pass
ipc.unix-socket	pass
ipc.futex	pass' 0 pass

# Exactly equal means: the ratio limit of one is a pass.
rm -rf "$out/fix"
series 500 500
expect 'ipc.pipe	pass
ipc.unix-socket	pass
ipc.futex	pass' 0 equal

# One workload slower on Tarwin: that budget fails, the rest pass.
rm -rf "$out/fix"
series 500 400
trial=1
while [ "$trial" -le 10 ]; do
    capture tarwin ipc.futex futex 900 0 "$trial"
    trial=$((trial + 1))
done
expect 'ipc.pipe	pass
ipc.unix-socket	pass
ipc.futex	fail' 1 fail

# A missing trial is no evidence, and malformed bytes are not a trial.
rm -rf "$out/fix"
series 500 400
rm "$out/fix/ipc.pipe/tarwin-7.log"
printf 'tarwin-ipc-round-trip\tv1\nsystem\tlinux\n' > "$out/fix/ipc.unix-socket/linux-2.log"
expect 'ipc.pipe	no-evidence
ipc.unix-socket	no-evidence
ipc.futex	pass' 1 evidence

# Evidence inconsistent inside the series — one trial on another processor —
# is the gate's refusal, not a regression verdict.
rm -rf "$out/fix"
series 500 400
rounds=200000
value=$((500 * 1000000))
nanoseconds=$((value * rounds / 1000))
printf 'tarwin-ipc-round-trip\tv1\nsystem\tlinux\nworkload\tpipe\ncpu\t3\nbytes\t64\nwarmup\t10000\nrounds\t%s\nnanoseconds\t%s\nfailures\t0\nmicroseconds\t500.000000\n' \
    "$rounds" "$nanoseconds" > "$out/fix/ipc.pipe/linux-4.log"
expect 'ipc.pipe	no-evidence
ipc.unix-socket	pass
ipc.futex	pass' 1 inconsistent

# A consistent series of the wrong workload in a budget's directory is
# substitution, not evidence for that budget.
rm -rf "$out/fix"
series 500 400
trial=1
while [ "$trial" -le 10 ]; do
    capture linux ipc.futex pipe 200 0 "$trial"
    capture tarwin ipc.futex pipe 150 0 "$trial"
    trial=$((trial + 1))
done
expect 'ipc.pipe	pass
ipc.unix-socket	pass
ipc.futex	no-evidence' 1 substitution

# Usage mistakes are neither passes nor evidence failures.
set +e
"$out/compare" >/dev/null 2>&1
usage_status=$?
set -e
if [ "$usage_status" -ne 2 ]; then
    echo "FAIL usage: exit $usage_status, want 2" >&2
    fail=1
fi

if [ "$fail" -ne 0 ]; then
    exit 1
fi
echo "compare-tests: all cases pass"
