#!/bin/sh
# Build and run the portable freestanding compile gate for the complete
# production probe composition. Both the host-tool build and every embedded
# compiler invocation it makes pass through the machine-wide Swift queue; a
# host without that queue has missing harness equipment rather than evidence
# about the modules.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

. "$root/conformance/swiftq.sh"

tarwin_conformance_compile swift build \
    --package-path "$root/tarwin-probe/probe-kernel/embedded-check" \
    --configuration release \
    --scratch-path "$out/build" \
    --product tarwin-probe-embedded-check \
    -j 1

tool="$(tarwin_conformance_compile swift build \
    --package-path "$root/tarwin-probe/probe-kernel/embedded-check" \
    --configuration release \
    --scratch-path "$out/build" \
    --show-bin-path)/tarwin-probe-embedded-check"
if [ ! -x "$tool" ]; then
    echo "tarwin-probe-embedded-check was not produced" >&2
    exit 1
fi

# Exercise the host tool's matrix driver without spending machine-wide compile
# capacity. The fake queue forwards exactly as swiftq does; the fake compiler
# records every target/module invocation and refuses one preflight plus one
# module in each of the other targets. The gate must still reach the terminal
# modules of those targets and must report every independent failure in one
# diagnostic rather than hiding later evidence behind the first refusal.
fakebin="$out/fakebin"
mkdir "$fakebin"
cat >"$fakebin/swiftq" <<'EOF'
#!/bin/sh
if [ "$1" != "run" ]; then
    echo "fake swiftq accepts only run" >&2
    exit 90
fi
shift
exec "$@"
EOF
cat >"$fakebin/swiftc" <<'EOF'
#!/bin/sh
target=
module=
typecheck=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -target)
            target=$2
            shift 2
            ;;
        -module-name)
            module=$2
            shift 2
            ;;
        -typecheck)
            typecheck=1
            shift
            ;;
        *)
            shift
            ;;
    esac
done
if [ "$typecheck" = 1 ]; then
    printf '%s embedded-preflight\n' "$target" >>"$FAKE_PROBE_LOG"
    if [ "${FAKE_PROBE_MODE:-}" != "success" ] && [ "$target" = "riscv64-none-none-eabi" ]; then
        exit 1
    fi
    exit 0
fi
printf '%s %s\n' "$target" "$module" >>"$FAKE_PROBE_LOG"
if [ "${FAKE_PROBE_MODE:-}" = "matrix" ]; then
    if [ "$target:$module" = "aarch64-none-none-elf:TarwinProbe" ] ||
        [ "$target:$module" = "x86_64-unknown-none-elf:TarwinProbeEntries" ]; then
        exit 1
    fi
fi
exit 0
EOF
chmod +x "$fakebin/swiftq" "$fakebin/swiftc"

: >"$out/fake-success.log"
if ! SWIFTC="$fakebin/swiftc" TARWIN_SWIFTQ="$fakebin/swiftq" \
    FAKE_PROBE_MODE=success FAKE_PROBE_LOG="$out/fake-success.log" \
    "$tool" >"$out/fake-success.out" 2>"$out/fake-success.err"; then
    echo "tarwin-probe-embedded-check fake success matrix failed" >&2
    cat "$out/fake-success.err" >&2
    exit 1
fi
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    if ! grep -F "Compiled TarwinProbeKernel and TarwinProbeVerified: $target" \
        "$out/fake-success.out" >/dev/null; then
        echo "tarwin-probe-embedded-check omitted success evidence for $target" >&2
        exit 1
    fi
done

: >"$out/fake-matrix.log"
if SWIFTC="$fakebin/swiftc" TARWIN_SWIFTQ="$fakebin/swiftq" \
    FAKE_PROBE_MODE=matrix FAKE_PROBE_LOG="$out/fake-matrix.log" \
    "$tool" >"$out/fake-matrix.out" 2>"$out/fake-matrix.err"; then
    echo "tarwin-probe-embedded-check fake failure matrix unexpectedly succeeded" >&2
    exit 1
fi
expected="freestanding compile failed for aarch64-none-none-elf:TarwinProbe x86_64-unknown-none-elf:TarwinProbeEntries riscv64-none-none-eabi:embedded-preflight"
if ! grep -F "$expected" "$out/fake-matrix.err" >/dev/null; then
    echo "tarwin-probe-embedded-check did not report the complete fake failure matrix" >&2
    cat "$out/fake-matrix.err" >&2
    exit 1
fi
for target in aarch64-none-none-elf x86_64-unknown-none-elf; do
    for module in TarwinProbeKernel TarwinProbeVerified; do
        count=$(awk -v target="$target" -v module="$module" \
            '$1 == target && $2 == module { n++ } END { print n + 0 }' "$out/fake-matrix.log")
        if [ "$count" != 1 ]; then
            echo "tarwin-probe-embedded-check stopped before $target:$module" >&2
            exit 1
        fi
    done
done
count=$(awk '$1 == "riscv64-none-none-eabi" && $2 != "embedded-preflight" { n++ } END { print n + 0 }' \
    "$out/fake-matrix.log")
if [ "$count" != 0 ]; then
    echo "tarwin-probe-embedded-check compiled riscv64 modules after its preflight refusal" >&2
    exit 1
fi

TARWIN_SWIFTQ=${TARWIN_SWIFTQ:-swiftq} "$tool"
