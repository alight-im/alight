#!/bin/sh
# Sourced by the power package's profile and Embedded-object checks. Submit
# every compiler invocation to the machine-wide queue. This is a shell
# function rather than a launcher because external commands such as nice
# cannot execute a shell function; the queue itself is the scheduling and
# concurrency boundary. TARWIN_SWIFTQ names the queue command when it is not
# `swiftq` on PATH.
tarwin_power_swiftq() {
  tarwin_power_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$tarwin_power_queue" ]; then
    tarwin_power_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$tarwin_power_queue" ]; then
    echo "swiftq is required for compiler invocations" >&2
    exit 2
  fi
  "$tarwin_power_queue" run "$@"
}
