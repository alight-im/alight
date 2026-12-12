#!/bin/sh
# Sourced by LibTessera's embedded-compile and target probes. It expects the
# caller's `tests` to name this directory and keeps the package's historical
# `libtessera_compile` entry point over the conformance harness's one compile
# boundary. That boundary submits every assembler, compiler, linker and
# object-tool invocation to the machine-wide compile queue without queueing
# the emulator or analysis time those invocations prepare; its
# toolchain-preserving, outer-admission and missing-equipment behavior is the
# conformance harness's, so the two cannot drift apart.
. "$tests/../../conformance/swiftq.sh"
libtessera_compile() {
    tarwin_conformance_compile "$@"
}
