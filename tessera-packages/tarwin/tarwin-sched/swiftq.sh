#!/bin/sh
# Sourced by the scheduler package's profile, Embedded-object and probe
# scripts. Submit every Swift compile, SwiftPM build, assembler, compiler,
# linker and object-tool invocation through the machine-wide queue;
# emulators and already-built test executables remain ordinary child
# processes. These are shell functions, so invoke them directly: external
# launchers such as nice, env or timeout cannot execute a function and would
# make validation stop before reaching the queue.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH.
tarwin_sched_swiftq() {
  tarwin_sched_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$tarwin_sched_queue" ]; then
    tarwin_sched_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$tarwin_sched_queue" ]; then
    echo "swiftq is required for compile, build and object-tool invocations" >&2
    exit 2
  fi
  "$tarwin_sched_queue" run "$@"
}

# Submit one compile-pipeline invocation to the same queue. The platform
# harness can place queue shims on PATH; never admit one of those shims as
# though it were the real tool. It exports the real toolchain beside them,
# so a standard tool name, including the basename of an absolute toolchain
# path, resolves through that explicit toolchain first. A script already
# running as one compile job executes the tool directly: queueing again
# there would nest one queue wait inside another.
tarwin_sched_compile() {
  tarwin_sched_tool=$1
  shift
  case ${tarwin_sched_tool##*/} in
    swift) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$tarwin_sched_tool} ;;
    swiftc) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-$tarwin_sched_tool} ;;
    clang) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-$tarwin_sched_tool} ;;
    ld.lld) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-$tarwin_sched_tool} ;;
    lld-link) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK:-$tarwin_sched_tool} ;;
    llvm-nm) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$tarwin_sched_tool} ;;
    llvm-objcopy) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$tarwin_sched_tool} ;;
    llvm-objdump) tarwin_sched_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$tarwin_sched_tool} ;;
  esac

  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$tarwin_sched_tool" "$@"
    return
  fi
  tarwin_sched_swiftq "$tarwin_sched_tool" "$@"
}
