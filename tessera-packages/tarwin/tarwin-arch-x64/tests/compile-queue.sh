#!/bin/sh
# Sourced by the x64 probe and conformance-gate scripts. Submit every
# assembler, compiler, linker and object-inspection invocation to the
# machine-wide compile queue without queueing the emulator or analysis time
# those invocations prepare.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH. A
# script already running as one compile job (TARWIN_SCRIPT_QUEUE or
# SWIFTQ_HELD) executes the tool directly: queueing again there would nest one
# queue wait inside another.
x64_swiftq_compile() {
  x64_compile_tool=$1
  shift
  # The platform harness may put its own queue shims first on PATH for probes
  # that are not queue-aware. Never queue one of those shims: it would admit
  # the same compile a second time inside this job. The harness exports the
  # real toolchain beside the shims, so use it whenever the invocation names
  # one of the standard tools, whether literally or through a shim path.
  case ${x64_compile_tool##*/} in
    swift) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$x64_compile_tool} ;;
    swiftc) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-$x64_compile_tool} ;;
    clang) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-$x64_compile_tool} ;;
    ld.lld) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-$x64_compile_tool} ;;
    llvm-nm) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$x64_compile_tool} ;;
    llvm-objcopy) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$x64_compile_tool} ;;
    llvm-objdump) x64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$x64_compile_tool} ;;
  esac

  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$x64_compile_tool" "$@"
    return
  fi

  x64_probe_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$x64_probe_queue" ]; then
    x64_probe_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$x64_probe_queue" ]; then
    echo "swiftq is required for x64 compiler invocations" >&2
    exit 2
  fi
  "$x64_probe_queue" run "$x64_compile_tool" "$@"
}
