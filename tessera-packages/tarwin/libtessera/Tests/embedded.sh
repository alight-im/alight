# Shared by check-embedded.sh and TargetProbe/run.sh: where the sources are
# and how one module is compiled for a freestanding target. Sourced, not run.
#
# Expects: tests (this directory). Sets: tarwin, native, swiftc, clang, lld,
# objcopy, objdump, nm. Tools are looked up on PATH; SWIFTC, CLANG, LLD,
# OBJCOPY, OBJDUMP and NM override them. compile-queue.sh admits their uses to
# the machine-wide compile queue through the conformance harness's boundary,
# with the platform harness's explicit toolchain winning over same-named queue
# shims.
. "$tests/compile-queue.sh"
tarwin=$(CDPATH= cd -- "$tests/../.." && pwd)
native_root="$tarwin/../libtessera/app/Backend/Tarwin"
# The word-transport backend is a sibling checkout, not a Tarwin package. Its
# absence is missing harness evidence: report the unrun probe in the exact
# form the host-suite runner classifies instead of letting the first compile
# look like a LibTessera regression.
if [ ! -f "$native_root/Package.swift" ]; then
    echo "LibTessera native backend: NOT RUN (libtessera/app/Backend/Tarwin is not present)" >&2
    exit 2
fi
native=$(CDPATH= cd -- "$native_root" && pwd)
swiftc=${SWIFTC:-swiftc}
clang=${CLANG:-clang}
lld=${LLD:-ld.lld}
objcopy=${OBJCOPY:-llvm-objcopy}
objdump=${OBJDUMP:-llvm-objdump}
nm=${NM:-llvm-nm}

# The modules LibTesseraNative is built from, in dependency order, as
# "name:directory" under $tarwin or, with a leading "@", under $native.
library_modules="
TarwinABI:tarwin-syscall/Sources/TarwinABI
TarwinTime:tarwin-time/Sources/TarwinTime
TarwinRandomCore:tarwin-security/random/Sources/TarwinRandomCore
TarwinIPC:tarwin-ipc/Sources/TarwinIPC
LibTesseraTarwin:@
LibTesseraPortRings:@ring-backend/Sources/LibTesseraPortRings
LibTesseraRandom:@random-backend/Sources/LibTesseraRandom
LibTesseraNative:libtessera/Sources/LibTesseraNative
"

# target_of <arch> sets target, archflags, kernelflags, asmflags, and the
# architecture package's module (archmodule) and what its entry assembly
# needs (entryflags).
target_of() {
    case $1 in
        aarch64)
            target=aarch64-none-none-elf
            # Kernel code must leave floating-point and vector registers
            # alone: the probe's entry code does not save them.
            kernelflags="-Xcc -mgeneral-regs-only"
            archflags=""
            archmodule=TarwinArchAarch64
            entryflags=""
            asmflags="-march=armv8.2-a" ;;
        x64)
            target=x86_64-unknown-none-elf
            kernelflags=""
            archflags="-Xcc -mno-red-zone"
            archmodule=TarwinArchX64
            entryflags="-ffreestanding"
            asmflags="" ;;
        rv64)
            target=riscv64-none-none-eabi
            kernelflags=""
            archflags="-Xcc -mcmodel=medany"
            archmodule=TarwinArchRv64
            # The entry assembly names extensions the assembler still calls
            # experimental; the copy routines use none of them.
            entryflags="-menable-experimental-extensions"
            asmflags="-march=rv64gc -mabi=lp64 -mno-relax" ;;
        *) echo "unknown architecture $1 (aarch64, x64 or rv64)" >&2; exit 2 ;;
    esac
}

# compile <swiftc arguments>: Embedded Swift, no allocation, modules in $dir.
compile() {
    # shellcheck disable=SC2086
    libtessera_compile "$swiftc" -target "$target" -wmo -parse-as-library -O -no-allocations \
        -enable-experimental-feature Embedded -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
        -enable-builtin-module -Xfrontend -disable-stack-protector \
        -Xfrontend -function-sections $archflags -I "$dir" "$@"
}

# library_sources <directory entry>: the Swift files of one library module.
library_sources() {
    case $1 in
        @) echo "$native"/CallNumbers.swift "$native"/Native*.swift ;;
        @*) echo "$native/${1#@}"/*.swift ;;
        *) echo "$tarwin/$1"/*.swift ;;
    esac
}

# build_library_modules: every module of $library_modules into $dir, the
# gate module as the native image a Tarwin program links. One module failing
# must not hide whether the rest of the matrix compiles; the exact failing
# target:module rows are left in built_module_failures and the result is
# nonzero for callers that only need the pass/fail fact.
build_library_modules() {
    built_module_failures=
    for entry in $library_modules; do
        name=${entry%%:*}
        echo "COMPILE $target:$name"
        # shellcheck disable=SC2046
        if ! compile -D TARWIN_NATIVE_IMAGE -module-name "$name" -emit-module \
            -emit-module-path "$dir/$name.swiftmodule" $(library_sources "${entry#*:}"); then
            built_module_failures="$built_module_failures $target:$name"
        fi
    done
    [ -z "$built_module_failures" ]
}
