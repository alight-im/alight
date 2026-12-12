#!/bin/sh
# Sourced by conformance scripts. Submit every Swift compile, SwiftPM build
# or test and every direct assembler, compiler, linker or object-tool
# invocation through the machine-wide queue; emulators, debuggers and
# already-built test executables remain ordinary child processes. These are
# shell functions, so invoke them directly: external launchers such as nice,
# env or timeout cannot execute a function and would make the validation stop
# before reaching the queue. The host-suite runner already runs the script
# process through nice.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH.
tarwin_conformance_swiftq() {
    tarwin_conformance_queue=${TARWIN_SWIFTQ:-}
    if [ -z "$tarwin_conformance_queue" ]; then
        tarwin_conformance_queue=$(command -v swiftq 2>/dev/null || true)
    fi
    if [ -z "$tarwin_conformance_queue" ]; then
        echo "swiftq is required for compile, build and test invocations" >&2
        exit 2
    fi
    "$tarwin_conformance_queue" run "$@"
}

# Submit one standard compile-pipeline invocation to the same queue: a
# SwiftPM build or test, or a direct assembler, compiler, linker or
# object-tool invocation. The platform harness can place queue shims on PATH;
# never admit one of those shims as though it were the real tool. It exports
# the real toolchain beside them, so a standard tool name, including the
# basename of an absolute toolchain path, resolves through that explicit
# toolchain first. A script already running as one compile job
# (TARWIN_SCRIPT_QUEUE or SWIFTQ_HELD) executes the tool directly: queueing
# again there would nest one queue wait inside another.
tarwin_conformance_compile() {
    tarwin_conformance_tool=$1
    shift
    case ${tarwin_conformance_tool##*/} in
        swift) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$tarwin_conformance_tool} ;;
        swiftc) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-$tarwin_conformance_tool} ;;
        clang) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-$tarwin_conformance_tool} ;;
        ld.lld) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-$tarwin_conformance_tool} ;;
        lld-link) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK:-$tarwin_conformance_tool} ;;
        llvm-nm) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$tarwin_conformance_tool} ;;
        llvm-objcopy) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$tarwin_conformance_tool} ;;
        llvm-objdump) tarwin_conformance_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$tarwin_conformance_tool} ;;
    esac

    if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
        "$tarwin_conformance_tool" "$@"
        return
    fi
    tarwin_conformance_swiftq "$tarwin_conformance_tool" "$@"
}
