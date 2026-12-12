#!/bin/sh
# Sourced by LibTessera's embedded-compile and target probes. Submit every
# assembler, compiler, linker and object-tool invocation to the machine-wide
# compile queue without queueing the emulator or analysis time those
# invocations prepare.
# TARWIN_SWIFTQ names the queue command when it is not `swiftq` on PATH. A
# script already running as one compile job (TARWIN_SCRIPT_QUEUE or
# SWIFTQ_HELD) executes the tool directly: queueing again there would nest one
# queue wait inside another. The platform harness can place queue shims on
# PATH; never admit one of those shims as though it were the real tool. It
# exports the real toolchain beside them, so a standard tool name resolves
# through that explicit toolchain first.
libtessera_compile() {
    libtessera_tool=$1
    shift
    case ${libtessera_tool##*/} in
        swift) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$libtessera_tool} ;;
        swiftc) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-$libtessera_tool} ;;
        clang) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-$libtessera_tool} ;;
        ld.lld) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-$libtessera_tool} ;;
        llvm-nm) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$libtessera_tool} ;;
        llvm-objcopy) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$libtessera_tool} ;;
        llvm-objdump) libtessera_tool=${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$libtessera_tool} ;;
    esac

    if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
        "$libtessera_tool" "$@"
        return
    fi

    libtessera_queue=${TARWIN_SWIFTQ:-}
    if [ -z "$libtessera_queue" ]; then
        libtessera_queue=$(command -v swiftq 2>/dev/null || true)
    fi
    if [ -z "$libtessera_queue" ]; then
        echo "swiftq is required for LibTessera compiler invocations" >&2
        exit 2
    fi
    "$libtessera_queue" run "$libtessera_tool" "$@"
}
