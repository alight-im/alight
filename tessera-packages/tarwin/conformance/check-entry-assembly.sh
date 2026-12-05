#!/bin/sh
# Cross-assemble and inspect the real privileged entry assembly for every
# accepted kernel architecture.  The architecture packages own the detailed
# object boundary checks; this conformance wrapper makes their diagnostics a
# first-class host-suite entry instead of leaving them as package-local debris.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/conformance/swiftq.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

for tool in clang python3 nice; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "entry assembly: $tool is required" >&2
    exit 2
  }
done
# The x64 diagnostic's relocation arithmetic uses the awk strtonum extension.
# The system awk on macOS does not provide it; that is an incomplete harness,
# not a defect in the kernel object under test.
awk 'BEGIN { exit strtonum("0x10") == 16 ? 0 : 1 }' >/dev/null 2>&1 || {
  echo "entry assembly: awk with strtonum is required" >&2
  exit 2
}

# Xcode keeps the LLVM inspection tools in its toolchain rather than on PATH.
# Expose the same commands through temporary launchers so the architecture
# diagnostics keep one portable command line on every host. A host with no
# direct or xcrun-discovered tool has missing harness evidence, never a kernel
# failure.
shim="$out/bin"
mkdir "$shim"
for tool in llvm-nm llvm-objdump; do
  if command -v "$tool" >/dev/null 2>&1; then
    continue
  fi
  if command -v xcrun >/dev/null 2>&1 && xcrun -f "$tool" >/dev/null 2>&1; then
    cat >"$shim/$tool" <<EOF
#!/bin/sh
exec xcrun $tool "\$@"
EOF
    chmod +x "$shim/$tool"
    PATH="$shim:$PATH"
    export PATH
  else
    echo "entry assembly: $tool is required" >&2
    exit 2
  fi
done

# Each diagnostic cross-assembles privileged entry code before inspecting it,
# so the whole diagnostic is one queued compile job. No diagnostic queues a
# nested job of its own.
nice -n 10 tarwin_conformance_swiftq sh "$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
nice -n 10 tarwin_conformance_swiftq sh "$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
nice -n 10 tarwin_conformance_swiftq sh "$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"

echo "entry assembly: all architectures cross-assembled and link boundaries checked"
