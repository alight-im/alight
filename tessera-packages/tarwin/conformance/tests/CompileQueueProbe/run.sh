#!/bin/sh
# Prove the conformance compile-queue boundary without running real compiler
# jobs. Fake toolchain commands stand in for the assembler, compilers,
# linkers and object tools, while a fake swiftq records every admission it
# receives. The helper under test must route compile-pipeline work through
# that queue, preserve the platform harness's explicit toolchain identities,
# and not nest another queue admission when the whole script already runs
# inside one.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
queue_helper="$here/../../swiftq.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
fakebin=$out/bin
mkdir -p "$fakebin"
log=$out/log
: >"$log"

cat >"$fakebin/swiftq" <<EOF
#!/bin/sh
echo "QUEUE:\$*" >>"$log"
[ "\$1" = run ] || exit 2
exit 0
EOF
chmod +x "$fakebin/swiftq"
for tool in clang swift swiftc ld.lld lld-link llvm-nm llvm-objdump llvm-objcopy; do
    cat >"$fakebin/$tool" <<EOF
#!/bin/sh
echo "TOOL:\${0##*/} \$*" >>"$log"
exit 0
EOF
    chmod +x "$fakebin/$tool"
done

queue_count() {
    grep -c '^QUEUE:run ' "$log" 2>/dev/null || true
}

test_path=$fakebin:/usr/bin:/bin
unset TARWIN_SCRIPT_QUEUE SWIFTQ_HELD TARWIN_SWIFTQ
unset TARWIN_EMBEDDED_TOOLCHAIN_CLANG TARWIN_EMBEDDED_TOOLCHAIN_SWIFT
unset TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
unset TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP
unset TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY
export CONFORMANCE_QUEUE_HELPER=$queue_helper

# SwiftPM, assembler, compiler, linker and object-inspection invocations are
# each compile-pipeline work and therefore each one is admitted separately.
: >"$log"
PATH=$test_path sh -c '
    . "$CONFORMANCE_QUEUE_HELPER"
    tarwin_conformance_compile clang -c probe.s -o probe.o
    tarwin_conformance_compile swift build -j 2
    tarwin_conformance_compile swift test -j 2 --filter CompileQueueProbe
    tarwin_conformance_compile swiftc -c probe.swift -o probe-swift.o
    tarwin_conformance_compile ld.lld probe.o -o probe.elf
    tarwin_conformance_compile lld-link /out:probe.exe probe.obj
    tarwin_conformance_compile llvm-objcopy -O binary probe.elf probe.bin
    tarwin_conformance_compile llvm-objdump -d probe.o
    tarwin_conformance_compile llvm-nm probe.o
'
[ "$(queue_count)" -eq 9 ] || {
    echo "conformance compile queue: compile-pipeline commands were not each admitted" >&2
    cat "$log" >&2
    exit 1
}

# The platform harness's explicit Embedded toolchain wins even when the
# invocation names the standard tool through a queue shim. The harness paths
# need not exist here: the queue record is evidence that compile work would
# invoke exactly those tools rather than admit a shim a second time.
shimbin=$out/shim-bin
mkdir "$shimbin"
for tool in swift swiftc clang ld.lld lld-link llvm-nm llvm-objdump llvm-objcopy; do
    printf '%s\n' '#!/bin/sh' 'exit 0' >"$shimbin/$tool"
    chmod +x "$shimbin/$tool"
done
: >"$log"
PATH=$test_path \
    TARWIN_EMBEDDED_TOOLCHAIN_SWIFT=/harness/swift \
    TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC=/harness/swiftc \
    TARWIN_EMBEDDED_TOOLCHAIN_CLANG=/harness/clang \
    TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD=/harness/ld.lld \
    TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK=/harness/lld-link \
    TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM=/harness/llvm-nm \
    TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY=/harness/llvm-objcopy \
    TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP=/harness/llvm-objdump \
    sh -c '
        . "$CONFORMANCE_QUEUE_HELPER"
        tarwin_conformance_compile swift --version
        tarwin_conformance_compile swiftc --version
        tarwin_conformance_compile clang --version
        tarwin_conformance_compile ld.lld --version
        tarwin_conformance_compile lld-link --version
        tarwin_conformance_compile llvm-nm --version
        tarwin_conformance_compile llvm-objcopy --version
        tarwin_conformance_compile llvm-objdump --version
    '
for tool in swift swiftc clang ld.lld lld-link llvm-nm llvm-objcopy llvm-objdump; do
    grep -F "QUEUE:run /harness/$tool --version" "$log" >/dev/null || {
        echo "conformance compile queue: harness $tool was not preserved" >&2
        cat "$log" >&2
        exit 1
    }
done
[ "$(queue_count)" -eq 8 ] || {
    echo "conformance compile queue: harness tool rewrite produced the wrong admissions" >&2
    cat "$log" >&2
    exit 1
}

# Scripts that discover a toolchain normally hold absolute paths to its
# standard tools. Those paths are still standard tool identities, so the
# harness's explicit Embedded toolchain wins over them as well; otherwise a
# same-named queue shim inside that directory would be admitted as the tool.
: >"$log"
PATH=$test_path \
    TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC=/harness/swiftc \
    TARWIN_EMBEDDED_TOOLCHAIN_CLANG=/harness/clang \
    TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD=/harness/ld.lld \
    sh -c '
        . "$CONFORMANCE_QUEUE_HELPER"
        tarwin_conformance_compile /toolchain/bin/swiftc --version
        tarwin_conformance_compile /toolchain/bin/clang --version
        tarwin_conformance_compile /toolchain/bin/ld.lld --version
    '
for tool in swiftc clang ld.lld; do
    grep -F "QUEUE:run /harness/$tool --version" "$log" >/dev/null || {
        echo "conformance compile queue: absolute harness $tool was not preserved" >&2
        cat "$log" >&2
        exit 1
    }
done
[ "$(queue_count)" -eq 3 ] || {
    echo "conformance compile queue: absolute tool rewrite produced the wrong admissions" >&2
    cat "$log" >&2
    exit 1
}

# A tool whose name is not one of the harness's standard shims keeps the
# caller's exact identity. This is what a nonstandard compiler or object-tool
# override means when it names its own executable.
: >"$log"
PATH=$test_path TARWIN_EMBEDDED_TOOLCHAIN_CLANG=/harness/clang sh -c '
    . "$CONFORMANCE_QUEUE_HELPER"
    tarwin_conformance_compile /tools/custom-clang -c probe.c
'
grep -F 'QUEUE:run /tools/custom-clang -c probe.c' "$log" >/dev/null || {
    echo "conformance compile queue: a nonstandard tool override was rewritten" >&2
    cat "$log" >&2
    exit 1
}

# A script already admitted as one compile job keeps compiler work inside
# that admission rather than nesting another queue wait. Both markers the
# platform harness and a manual submission can supply have the same meaning.
for marker in TARWIN_SCRIPT_QUEUE SWIFTQ_HELD; do
    : >"$log"
    PATH=$test_path env "$marker=yes" sh -c '
        . "$CONFORMANCE_QUEUE_HELPER"
        tarwin_conformance_compile clang -c outer.s -o outer.o
    '
    [ "$(queue_count)" -eq 0 ] || {
        echo "conformance compile queue: $marker nested a further queue admission" >&2
        cat "$log" >&2
        exit 1
    }
    grep -Fx 'TOOL:clang -c outer.s -o outer.o' "$log" >/dev/null || {
        echo "conformance compile queue: $marker did not execute the tool inside the admission" >&2
        cat "$log" >&2
        exit 1
    }
    [ "$(grep -c '^TOOL:' "$log" 2>/dev/null || true)" -eq 1 ] || {
        echo "conformance compile queue: $marker executed the tool more than once" >&2
        cat "$log" >&2
        exit 1
    }
done

# TARWIN_SWIFTQ names a queue command that is not on PATH.
custom_queue=$out/custom-swiftq
cat >"$custom_queue" <<EOF
#!/bin/sh
echo "CUSTOM:\$*" >>"$log"
exit 0
EOF
chmod +x "$custom_queue"
: >"$log"
PATH=/usr/bin:/bin TARWIN_SWIFTQ="$custom_queue" sh -c '
    . "$CONFORMANCE_QUEUE_HELPER"
    tarwin_conformance_compile ld.lld probe.o -o probe.elf
'
grep -F 'CUSTOM:run ld.lld probe.o -o probe.elf' "$log" >/dev/null || {
    echo "conformance compile queue: TARWIN_SWIFTQ was not honoured" >&2
    cat "$log" >&2
    exit 1
}

# Without an outer admission there is no silent unqueued fallback, and the
# refusal is the host-suite runner's missing-equipment exit rather than a
# compile failure attributed to the package under test.
mkdir "$out/no-queue-bin"
for tool in clang swift swiftc ld.lld lld-link llvm-nm llvm-objdump llvm-objcopy; do
    cp "$fakebin/$tool" "$out/no-queue-bin/$tool"
done
set +e
PATH="$out/no-queue-bin:/usr/bin:/bin" sh -c \
    '. "$0"; tarwin_conformance_compile clang -c probe.s -o probe.o' \
    "$queue_helper" >"$out/missing.out" 2>"$out/missing.err"
missing_status=$?
set -e
[ "$missing_status" -eq 2 ] || {
    echo "conformance compile queue: missing swiftq exited $missing_status, not 2" >&2
    cat "$out/missing.err" >&2
    exit 1
}
grep -F 'swiftq is required for compile, build and test invocations' "$out/missing.err" >/dev/null || {
    echo "conformance compile queue: missing swiftq did not name the equipment" >&2
    cat "$out/missing.err" >&2
    exit 1
}

echo "conformance compile queue: admissions, absolute and harness toolchain identity, outer-admission behavior and missing-equipment refusal passed"
