# Select a clang able to assemble rv64 baremetal objects for every probe in
# this package. This file is sourced, not executed: it sets `clang` in the
# caller. RV64_CLANG wins unexamined. Otherwise the first working candidate
# of `clang` on PATH, the host package manager's llvm installation (reported
# by the package manager itself, never a hard-coded location) and the
# versioned clang binaries on PATH is used. When none assembles a trivial
# rv64 object the probe is reported NOT RUN and exits successfully, matching
# the missing-qemu convention: a host without the toolchain proves nothing
# about the port. The capability probe matters because the Xcode clang
# accepts rv64 target arguments yet its backend cannot assemble them.
if [ "${RV64_CLANG:-}" ]; then
  clang=$RV64_CLANG
elif clang --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 \
  -x assembler -c /dev/null -o /dev/null >/dev/null 2>&1; then
  clang=clang
else
  clang=
  if command -v brew >/dev/null 2>&1; then
    rv64_llvm_prefix=$(brew --prefix llvm 2>/dev/null) || rv64_llvm_prefix=
    if [ -n "$rv64_llvm_prefix" ] \
      && "$rv64_llvm_prefix/bin/clang" --target=riscv64-unknown-elf \
        -march=rv64i -mabi=lp64 -x assembler -c /dev/null -o /dev/null \
        >/dev/null 2>&1; then
      clang=$rv64_llvm_prefix/bin/clang
    fi
  fi
  if [ -z "$clang" ]; then
    for rv64_clang_version in 21 20 19 18 17 16; do
      if command -v "clang-$rv64_clang_version" >/dev/null 2>&1 \
        && "clang-$rv64_clang_version" --target=riscv64-unknown-elf \
          -march=rv64i -mabi=lp64 -x assembler -c /dev/null -o /dev/null \
          >/dev/null 2>&1; then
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
