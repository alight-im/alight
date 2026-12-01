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

for tool in clang python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "entry assembly: $tool is required" >&2
    exit 2
  }
done
# The diagnostics use only portable awk; the relocation arithmetic that once
# required the strtonum extension no longer does, so a host without a
# strtonum-capable awk is not missing harness evidence.

# A complete LLVM installation discovered through the package manager knows
# every accepted kernel architecture; Xcode's toolchain binutils cannot
# inspect rv64 objects. Prefer the package manager's installation when its
# inspection tools are present, exactly as the architecture diagnostics
# discover their clang, so every diagnostic resolves clang, llvm-nm and
# llvm-objdump from one capable installation.
if command -v brew >/dev/null 2>&1; then
  llvm_prefix=$(brew --prefix llvm 2>/dev/null || true)
  if [ -n "$llvm_prefix" ] && [ -x "$llvm_prefix/bin/llvm-nm" ] \
    && [ -x "$llvm_prefix/bin/llvm-objdump" ]; then
    PATH="$llvm_prefix/bin:$PATH"
    export PATH
  fi
fi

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
tarwin_conformance_swiftq sh "$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
tarwin_conformance_swiftq sh "$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
tarwin_conformance_swiftq sh "$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"

echo "entry assembly: all architectures cross-assembled and link boundaries checked"
