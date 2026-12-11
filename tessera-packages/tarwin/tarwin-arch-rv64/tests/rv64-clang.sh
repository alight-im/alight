# Select a clang able to assemble rv64 baremetal objects for every probe in
# this package. This file is sourced, not executed: it sets `clang` in the
# caller. RV64_CLANG wins unexamined, then the platform harness's
# TARWIN_EMBEDDED_TOOLCHAIN_CLANG. Otherwise the first working candidate
# of `clang` on PATH, the host package manager's llvm installation (reported
# by the package manager itself, never a hard-coded location) and the
# versioned clang binaries on PATH is used. The harness's Embedded Swift
# tools likewise win for the compile-pipeline shims; outside that harness
# EMBEDDED_SWIFTC and EMBEDDED_LLD name the swift.org compiler and linker,
# with the compiler's sibling ld.lld preferred over an unrelated host one.
# The harness's LLVM object-tool identities are preserved for the same
# reason. When none assembles a trivial
# rv64 object the probe is reported NOT RUN and exits successfully, matching
# the missing-qemu convention: a host without the toolchain proves nothing
# about the port. The capability probe matters because the Xcode clang
# accepts rv64 target arguments yet its backend cannot assemble them.
rv64_compile_queue_dir=${TMPDIR:-/tmp}/tarwin-rv64-compile-queue-$(id -u)
case $PATH in
  "$rv64_compile_queue_dir":*)
    # A probe driver may spawn a build child after installing these shims.
    # Remove the shim directory once for toolchain selection in that child;
    # the bottom of this file installs it again after the real tools are known.
    PATH=${PATH#"$rv64_compile_queue_dir":}
    export PATH
    ;;
esac

rv64_compile_probe() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    "$@"
    return "$?"
  fi
  rv64_probe_queue=${TARWIN_SWIFTQ:-}
  if [ -z "$rv64_probe_queue" ]; then
    rv64_probe_queue=$(command -v swiftq 2>/dev/null || true)
  fi
  if [ -z "$rv64_probe_queue" ]; then
    echo "swiftq is required for rv64 compiler capability probes" >&2
    exit 1
  fi
  "$rv64_probe_queue" run "$@"
}

if [ "${TARWIN_SCRIPT_QUEUE:-}" != yes ] && [ -z "${SWIFTQ_HELD:-}" ] \
  && [ -z "${TARWIN_SWIFTQ:-}" ] && ! command -v swiftq >/dev/null 2>&1; then
  echo "swiftq is required for rv64 compiler capability probes and compile-pipeline invocations" >&2
  exit 1
fi

if [ "${RV64_CLANG:-}" ]; then
  clang=$RV64_CLANG
elif [ "${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-}" ]; then
  clang=$TARWIN_EMBEDDED_TOOLCHAIN_CLANG
elif [ -n "${RV64_COMPILE_REAL_CLANG:-}" ] \
  && [ -x "$RV64_COMPILE_REAL_CLANG" ]; then
  # A probe driver may have installed the compile-queue shims below before
  # spawning its build child. Start that child from the real compiler the
  # driver selected rather than resolving `clang` back to the shim itself.
  clang=$RV64_COMPILE_REAL_CLANG
elif rv64_compile_probe clang --target=riscv64-unknown-elf -march=rv64i \
  -mabi=lp64 -x assembler -c /dev/null -o /dev/null >/dev/null 2>&1; then
  clang=clang
else
  clang=
  if command -v brew >/dev/null 2>&1; then
    rv64_llvm_prefix=$(brew --prefix llvm 2>/dev/null) || rv64_llvm_prefix=
    if [ -n "$rv64_llvm_prefix" ] \
      && rv64_compile_probe "$rv64_llvm_prefix/bin/clang" \
        --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 \
        -x assembler -c /dev/null -o /dev/null >/dev/null 2>&1; then
      clang=$rv64_llvm_prefix/bin/clang
    fi
  fi
  if [ -z "$clang" ]; then
    for rv64_clang_version in 21 20 19 18 17 16; do
      if command -v "clang-$rv64_clang_version" >/dev/null 2>&1 \
        && rv64_compile_probe "clang-$rv64_clang_version" \
          --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 \
          -x assembler -c /dev/null -o /dev/null >/dev/null 2>&1; then
        clang=clang-$rv64_clang_version
        break
      fi
    done
  fi
  if [ -z "$clang" ]; then
    echo "rv64 probe: NOT RUN, no clang assembles rv64 baremetal objects; set RV64_CLANG to one that does" >&2
    exit 0
  fi
fi

# The probes inspect and link objects with the llvm binutils. When those are
# absent from PATH but sit beside the chosen clang, as in a package
# manager's llvm installation that links only some of its tools, put that
# directory first on PATH so llvm-nm, llvm-objdump and ld.lld resolve to the
# same installation the objects were assembled with.
if ! command -v llvm-nm >/dev/null 2>&1; then
  rv64_clang_resolved=$(command -v "$clang" 2>/dev/null) || rv64_clang_resolved=
  case $rv64_clang_resolved in
    */*)
      if [ -x "${rv64_clang_resolved%/*}/llvm-nm" ]; then
        PATH="${rv64_clang_resolved%/*}:$PATH"
        export PATH
      fi
      ;;
  esac
fi

# Every compile, assemble, link and object-inspection invocation of a probe
# or gate sourcing this file is machine-wide queue work. Materialize small
# command shims in the user's temporary directory. They resolve back to the
# tools selected above through environment variables, so no probe script has
# to know where the toolchain lives and a literal `swiftc`, `swift`, `ld.lld`
# or LLVM object-tool lookup is admitted exactly like `$clang`. When the
# platform harness already queued the whole script (`TARWIN_SCRIPT_QUEUE`) or
# the caller manually submitted it (`SWIFTQ_HELD`), the shims call the real
# tools directly: nesting one queue wait inside that admission can deadlock a
# saturated shared machine. Otherwise a missing
# queue is harness evidence missing, never a silent unqueued compile.
rv64_compile_real_clang=$(command -v "$clang" 2>/dev/null) || rv64_compile_real_clang=
if [ -z "$rv64_compile_real_clang" ]; then
  rv64_compile_real_clang=$clang
fi
RV64_COMPILE_REAL_CLANG=$rv64_compile_real_clang
RV64_COMPILE_REAL_SWIFT=${RV64_COMPILE_REAL_SWIFT:-${TARWIN_EMBEDDED_TOOLCHAIN_SWIFT:-$(command -v swift 2>/dev/null || true)}}
rv64_embedded_swiftc=${TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC:-${EMBEDDED_SWIFTC:-}}
if [ -z "${RV64_COMPILE_REAL_SWIFTC:-}" ]; then
  if [ -n "$rv64_embedded_swiftc" ]; then
    RV64_COMPILE_REAL_SWIFTC=$rv64_embedded_swiftc
  else
    RV64_COMPILE_REAL_SWIFTC=$(command -v swiftc 2>/dev/null || true)
  fi
fi
if [ -z "${RV64_COMPILE_REAL_LD_LLD:-}" ]; then
  if [ -n "${TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD:-}" ]; then
    RV64_COMPILE_REAL_LD_LLD=$TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
  elif [ -n "${EMBEDDED_LLD:-}" ]; then
    RV64_COMPILE_REAL_LD_LLD=$EMBEDDED_LLD
  else
    rv64_compile_swiftc_path=$RV64_COMPILE_REAL_SWIFTC
    case $rv64_compile_swiftc_path in
      */*) ;;
      *) rv64_compile_swiftc_path=$(command -v "$rv64_compile_swiftc_path" 2>/dev/null || true) ;;
    esac
    rv64_embedded_ld=
    if [ -n "$rv64_compile_swiftc_path" ] && [ -x "$rv64_compile_swiftc_path" ]; then
      rv64_embedded_bin=$(CDPATH= cd -- "$(dirname -- "$rv64_compile_swiftc_path")" 2>/dev/null && pwd) \
        || rv64_embedded_bin=
      if [ -n "$rv64_embedded_bin" ] && [ -x "$rv64_embedded_bin/ld.lld" ]; then
        rv64_embedded_ld=$rv64_embedded_bin/ld.lld
      fi
    fi
    RV64_COMPILE_REAL_LD_LLD=${rv64_embedded_ld:-$(command -v ld.lld 2>/dev/null || true)}
  fi
fi
RV64_COMPILE_REAL_LLVM_NM=${RV64_COMPILE_REAL_LLVM_NM:-${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM:-$(command -v llvm-nm 2>/dev/null || true)}}
RV64_COMPILE_REAL_LLVM_OBJDUMP=${RV64_COMPILE_REAL_LLVM_OBJDUMP:-${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP:-$(command -v llvm-objdump 2>/dev/null || true)}}
RV64_COMPILE_REAL_LLVM_OBJCOPY=${RV64_COMPILE_REAL_LLVM_OBJCOPY:-${TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY:-$(command -v llvm-objcopy 2>/dev/null || true)}}
export RV64_COMPILE_REAL_CLANG RV64_COMPILE_REAL_SWIFT RV64_COMPILE_REAL_SWIFTC
export RV64_COMPILE_REAL_LD_LLD RV64_COMPILE_REAL_LLVM_NM
export RV64_COMPILE_REAL_LLVM_OBJDUMP RV64_COMPILE_REAL_LLVM_OBJCOPY

if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
  RV64_COMPILE_QUEUE_ACTIVE=0
else
  RV64_COMPILE_QUEUE_ACTIVE=1
fi
export RV64_COMPILE_QUEUE_ACTIVE

if [ -L "$rv64_compile_queue_dir" ]; then
  echo "rv64 compile-queue shim directory must not be a symbolic link" >&2
  exit 1
fi
mkdir -p "$rv64_compile_queue_dir"
chmod 700 "$rv64_compile_queue_dir"

rv64_write_compile_shim() { # tool name
  rv64_shim_name=$1
  rv64_shim_tmp=$rv64_compile_queue_dir/.$rv64_shim_name.$$
  cat >"$rv64_shim_tmp" <<'SHIM'
#!/bin/sh
case ${0##*/} in
  clang) tool=${RV64_COMPILE_REAL_CLANG:-} ;;
  swift) tool=${RV64_COMPILE_REAL_SWIFT:-} ;;
  swiftc) tool=${RV64_COMPILE_REAL_SWIFTC:-} ;;
  ld.lld) tool=${RV64_COMPILE_REAL_LD_LLD:-} ;;
  llvm-nm) tool=${RV64_COMPILE_REAL_LLVM_NM:-} ;;
  llvm-objdump) tool=${RV64_COMPILE_REAL_LLVM_OBJDUMP:-} ;;
  llvm-objcopy) tool=${RV64_COMPILE_REAL_LLVM_OBJCOPY:-} ;;
  *) tool= ;;
esac
if [ -z "$tool" ]; then
  echo "rv64 compile queue: no real tool is known for ${0##*/}" >&2
  exit 1
fi
if [ "${RV64_COMPILE_QUEUE_ACTIVE:-0}" = 1 ]; then
  if [ -n "${TARWIN_SWIFTQ:-}" ]; then
    exec "$TARWIN_SWIFTQ" run "$tool" "$@"
  fi
  exec swiftq run "$tool" "$@"
fi
exec "$tool" "$@"
SHIM
  chmod +x "$rv64_shim_tmp"
  mv -f "$rv64_shim_tmp" "$rv64_compile_queue_dir/$rv64_shim_name"
}

for rv64_compile_tool in clang swift swiftc ld.lld llvm-nm llvm-objdump llvm-objcopy; do
  rv64_write_compile_shim "$rv64_compile_tool"
done
clang=$rv64_compile_queue_dir/clang
PATH="$rv64_compile_queue_dir:$PATH"
export PATH
