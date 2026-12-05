#!/bin/sh
# Run the Security cases implemented by the conformance guest.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec nice -n 10 sh "$here/guest/run-plan.sh" "security guest" \
    security.capability-only security.cpu-admission \
    security.speculation-cpu-model security.key-isolation
