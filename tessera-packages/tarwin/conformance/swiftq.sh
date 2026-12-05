#!/bin/sh
# Sourced by conformance scripts. Submit every Swift compile, build or test
# through the machine-wide queue; emulators, debuggers and already-built test
# executables remain ordinary child processes. This is a shell function, so
# invoke it directly: external launchers such as nice, env or timeout cannot
# execute a function and would make the validation stop before reaching the
# queue. The host-suite runner already runs the script process through nice.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH.
tarwin_conformance_swiftq() {
    tarwin_conformance_queue=${TARWIN_SWIFTQ:-}
    if [ -z "$tarwin_conformance_queue" ]; then
        tarwin_conformance_queue=$(command -v swiftq 2>/dev/null || true)
    fi
    if [ -z "$tarwin_conformance_queue" ]; then
        echo "swiftq is required for Swift compile, build and test invocations" >&2
        exit 2
    fi
    "$tarwin_conformance_queue" run "$@"
}
