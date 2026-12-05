#!/bin/sh
# Run the loader and code-signing suite (Tarwin.md section 34.1) on QEMU for
# aarch64, x64 and rv64: the kernel loader and security modules, compiled
# freestanding as Embedded Swift without allocation, judging a signed image
# on the machine.  Give one or more of `aarch64`, `x64`, `rv64` to run only
# those.  CAPTURE_DIR, when set, receives each ISA's output as
# `loader-<isa>.capture`.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
loader=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$loader/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
[ "$#" -gt 0 ] || set -- aarch64 x64 rv64

# Each guest judges a signed image of its own machine.  On aarch64 the image
# integrity suite keeps the initial-process image of the interoperability boot
# set, the same bytes the hosted loader tests authenticate, signed outside this
# repository's code.  Every ISA also carries the repository-signed closure
# fixture: `probe-fixture` lays out the executable and ProbeLib framework and
# writes nothing the loader does not admit on the host.  On x64 and rv64 that
# executable is the image under test; on aarch64 it is additional closure
# evidence beside the independently signed image.
fixture() {
  if [ "$1" = aarch64 ]; then
    [ -x "$out/extract" ] || nice -n 10 swiftc -O "$here/Extract.swift" -o "$out/extract"
    "$out/extract" "$loader/w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR" \
      "$2/init.elf" "$2/root.der"
  fi
  if [ ! -x "$out/build/release/probe-fixture" ]; then
    # TarwinSecurity uses Swift 26 runtime types on the host; without an
    # explicit macOS 26 target SwiftPM still uses the dependency package's
    # older deployment floor for this host-only fixture build.
    if [ "$(uname)" = Darwin ]; then
      hosttriple="--triple $(uname -m)-apple-macosx26.0"
    else
      hosttriple=
    fi
    # Word splitting is deliberate: the optional pair expands to two
    # arguments on Darwin and to nothing elsewhere.
    # shellcheck disable=SC2086
    nice -n 10 swift build --package-path "$loader" --scratch-path "$out/build" \
      -c release -j 2 --product probe-fixture $hosttriple </dev/null >"$out/build.log" 2>&1 || {
      cat "$out/build.log" >&2
      exit 1
    }
  fi
  if [ "$1" = aarch64 ]; then
    "$out/build/release/probe-fixture" "$1" \
      "$2/closure.elf" "$2/closure-root.der" "$2/library.elf"
  else
    "$out/build/release/probe-fixture" "$1" "$2/init.elf" "$2/root.der" "$2/library.elf"
    cp "$2/init.elf" "$2/closure.elf"
    cp "$2/root.der" "$2/closure-root.der"
  fi
}

for isa in "$@"; do
  case "$isa" in
    aarch64)
      triple=aarch64-none-none-elf
      assemble="clang --target=aarch64-none-elf"
      flags="-Xcc -mgeneral-regs-only"
      arch=tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm ;;
    x64)
      triple=x86_64-unknown-none-elf
      assemble="clang --target=x86_64-unknown-none-elf"
      flags="-Xcc -mno-red-zone"
      arch=tarwin-arch-x64/Sources/TarwinArchX64Asm ;;
    rv64)
      triple=riscv64-none-none-eabi
      assemble="clang --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax -menable-experimental-extensions"
      flags="-Xcc -mcmodel=medany"
      arch=tarwin-arch-rv64/Sources/TarwinArchRv64Asm ;;
    *)
      echo "unknown ISA $isa: use aarch64, x64 or rv64" >&2
      exit 2 ;;
  esac
  work="$out/$isa"
  mkdir "$work"
  compile="nice -n 10 ${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}} -wmo -parse-as-library -target $triple \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -O -no-allocations $flags -Xfrontend -disable-stack-protector \
    -Xfrontend -function-sections -I $work"

  $assemble -c "$here/Boot-$isa.S" -o "$work/Boot.o"
  fixture "$isa" "$work"
  $assemble -I "$work" -c "$here/Fixture.S" -o "$work/Fixture.o"
  $assemble -c "$tarwin/$arch/Memory.S" -o "$work/Memory.o"
  $compile -module-name TarwinSecurity \
    -emit-module -emit-module-path "$work/TarwinSecurity.swiftmodule" \
    "$tarwin/tarwin-security/Sources/TarwinSecurity"/*.swift -c -o "$work/Security.o"
  $compile -module-name TarwinLoader \
    -emit-module -emit-module-path "$work/TarwinLoader.swiftmodule" \
    "$loader/Sources/TarwinLoader"/*.swift -c -o "$work/Loader.o"
  $compile -module-name LoaderExecutionProbe "$here/Probe.swift" -c -o "$work/Probe.o"

  objects="$work/Boot.o $work/Fixture.o $work/Probe.o $work/Loader.o $work/Security.o $work/Memory.o"
  case "$isa" in
    aarch64) base=0x40080000 ;;
    rv64) base=0x80200000 ;;
    x64) base= ;;
  esac
  if [ -n "$base" ]; then
    cat >"$work/layout.ld" <<LAYOUT
ENTRY(_start)
SECTIONS {
  . = $base;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) *(.sdata*) }
  .bss : { *(.bss*) *(.sbss*) *(COMMON) }
}
LAYOUT
    # shellcheck disable=SC2086
    ld.lld --gc-sections -T "$work/layout.ld" $objects -o "$work/probe.elf"
  else
    # shellcheck disable=SC2086
    ld.lld --gc-sections -z max-page-size=4096 -T "$here/x64.ld" $objects -o "$work/probe.elf"
  fi

  log="$work/capture"
  set +e
  case "$isa" in
    aarch64)
      timeout 600s qemu-system-aarch64 \
        -machine virt,gic-version=3,secure=off,virtualization=on \
        -cpu max -accel tcg -smp 1 -m 256M -nodefaults -nographic \
        -serial none -monitor none -kernel "$work/probe.elf" \
        -semihosting-config enable=on,target=native -icount shift=0 >"$log" 2>&1
      status=$?
      expected=0 ;;
    rv64)
      timeout 600s qemu-system-riscv64 -machine virt -cpu rv64 -accel tcg -smp 1 -m 256M \
        -nodefaults -nographic -serial stdio -monitor none -kernel "$work/probe.elf" \
        -icount shift=0 >"$log" 2>&1
      status=$?
      expected=0 ;;
    x64)
      timeout 600s qemu-system-x86_64 -accel tcg -cpu max -smp 1 -m 256 -display none \
        -nodefaults -monitor none -no-reboot -machine q35 -icount shift=0 \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
        -serial "file:$log" -kernel "$work/probe.elf" >"$work/qemu.log" 2>&1
      status=$?
      expected=33 ;;
  esac
  set -e
  cat "$log"
  if [ "$status" -ne "$expected" ]; then
    echo "$isa loader execution probe: qemu exited with status $status" >&2
    exit 1
  fi
  if grep -q '^FAIL' "$log"; then
    echo "$isa loader execution probe: a case failed" >&2
    exit 1
  fi
  grep -Fx "LOADER-EXECUTION-PROBE $isa" "$log" >/dev/null
  # The relocation capture is complete: its header, one row per kind and
  # its end, in that order.
  [ "$(grep -c '^loader-relocation	' "$log")" -eq 2 ]
  sed -n '/^tarwin-loader-relocation-coverage	/,/^end	tarwin-loader-relocation-coverage$/p' \
    "$log" | [ "$(wc -l)" -eq 4 ]
  if [ -n "${CAPTURE_DIR:-}" ]; then
    grep -v '^LOADER-EXECUTION-PROBE ' "$log" >"$CAPTURE_DIR/loader-$isa.capture"
  fi
  echo "$isa: signed image admitted; tampered, expired, revoked, wrong-train and wrong-target images refused; pages verified at page-in; signed records bound; signed dependency closure ordered and handed off"
done
