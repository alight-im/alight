#!/bin/sh
# Sourced by the aarch64 probe and conformance-gate scripts. Submit every
# assembler, compiler, linker and object-inspection invocation to the
# machine-wide compile queue without queueing the emulator or analysis time
# those invocations prepare.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH. A
# script already running as one compile job (TARWIN_SCRIPT_QUEUE or
# SWIFTQ_HELD) executes the tool directly: queueing again there would nest one
# queue wait inside another.
aarch64_swiftq_compile() {
  aarch64_compile_tool=$1
  shift
  # The platform harness may put its own queue shims first on PATH for probes
  # that are not queue-aware. Never queue one of those shims: it would admit
  # the same compile a second time inside this job. The harness exports the
  # real toolchain beside the shims, so use it whenever the invocation names
  # one of the standard tools, whether literally or through a shim path.
  case ${aarch64_compile_tool##*/} in
    swift) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$aarch64_compile_tool} ;;
    swiftc) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-$aarch64_compile_tool} ;;
    clang) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-$aarch64_compile_tool} ;;
    ld.lld) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-$aarch64_compile_tool} ;;
    llvm-nm) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$aarch64_compile_tool} ;;
    llvm-objcopy) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$aarch64_compile_tool} ;;
    llvm-objdump) aarch64_compile_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$aarch64_compile_tool} ;;
  esac

  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$aarch64_compile_tool" "$@"
    return
  fi

  aarch64_probe_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$aarch64_probe_queue" ]; then
    aarch64_probe_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$aarch64_probe_queue" ]; then
    echo "swiftq is required for aarch64 compiler invocations" >&2
    exit 2
  fi
  "$aarch64_probe_queue" run "$aarch64_compile_tool" "$@"
}

# Queue one host-side build driver as a single admission without rewriting it
# to the embedded compile toolchain. Use this only for tools such as SwiftPM
# that themselves own a host build graph; probe compile, link and object
# pipeline steps use `aarch64_swiftq_compile` so each exact tool identity is
# visible to the queue. Serialise the driver inside its admission; it must
# not fan out parallel compiler jobs on this machine.
aarch64_swiftq_host() {
  aarch64_host_tool=$1
  shift
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$aarch64_host_tool" "$@"
    return
  fi

  aarch64_host_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$aarch64_host_queue" ]; then
    aarch64_host_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$aarch64_host_queue" ]; then
    echo "swiftq is required for aarch64 host build invocations" >&2
    exit 2
  fi
  "$aarch64_host_queue" run "$aarch64_host_tool" "$@"
}
