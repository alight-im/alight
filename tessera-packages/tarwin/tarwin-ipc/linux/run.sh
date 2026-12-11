#!/bin/sh
# Build the Linux side of the IPC round-trip gate and run its trials: ten
# each of the pipe, Unix-socket and futex ping-pong (Tarwin section 34.2).
#
#   sh run.sh <output directory> [ping-pong options, e.g. --cpu 2 --rounds 200000]
#
# Writes each trial's capture to <output>/<key>/linux-<trial>.log and prints
# one line per trial: key, trial, value, unit. A trial without a value stops
# the run. TRIALS changes the count; CC names the compiler.
set -eu

if [ "$(uname -s)" != Linux ]; then
    echo "the comparator measures Linux; this host is $(uname -s)" >&2
    exit 77
fi
out=${1:?usage: run.sh <output directory> [ping-pong options]}
shift
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mkdir -p "$out"
trials=${TRIALS:-10}
case $trials in
    ''|*[!0-9]*|0)
        echo "TRIALS must be a positive decimal integer" >&2
        exit 2
        ;;
esac
"${CC:-cc}" -O2 -Wall -Wextra -o "$out/ping-pong" "$here/ping-pong.c"

for workload in pipe unix-socket futex; do
    key=ipc.$workload
    mkdir -p "$out/$key"
    trial=1
    while [ "$trial" -le "$trials" ]; do
        log=$out/$key/linux-$trial.log
        if ! "$out/ping-pong" "$workload" "$@" >"$log"; then
            echo "$key trial $trial failed; see $log" >&2
            exit 1
        fi
        value=$(awk -F '\t' '$1 == "microseconds" { print $2 }' "$log")
        printf '%s\t%s\t%s\tmicroseconds\n' "$key" "$trial" "$value"
        trial=$((trial + 1))
    done
done
