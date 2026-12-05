#!/bin/sh
# Sourced by the x64 probe scripts. Submit every assembler, compiler and
# linker invocation to the machine-wide compile queue without queueing the
# emulator time those invocations prepare. TARWIN_SWIFTQ names the queue
# command when it is not `swiftq` on PATH. A probe already running as one
# compile job (TARWIN_SCRIPT_QUEUE or SWIFTQ_HELD) executes the tool directly:
# queueing again there would nest one queue wait inside another.
x64_swiftq_compile() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$@"
    return
  fi

  x64_probe_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$x64_probe_queue" ]; then
    x64_probe_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$x64_probe_queue" ]; then
    echo "swiftq is required for x64 probe compiler invocations" >&2
    exit 2
  fi
  "$x64_probe_queue" run "$@"
}
