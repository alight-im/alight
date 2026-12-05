#!/bin/bash
# Regression-test the release automation scripts in this directory against
# synthetic fixtures. The release workflow only runs when somebody publishes
# a tag, so without these tests a script regression is first discovered by a
# failed or — worse — a wrongly published release. Each section builds a
# minimal fixture in a scratch directory and asserts both the accepting and
# the refusing behaviour of the script under test, because a validation that
# cannot fail is not evidence.
#
# Usage: test_release_scripts.sh
# Requires bash, git, awk and — for the detect_dirty.swift section — a swift
# toolchain on PATH. It deliberately avoids Python: the release container
# carries Swift but does not promise a Python interpreter, so making the
# harness depend on one would keep release validation red for environmental
# reasons rather than evidence.
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/tarwin-release-script-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT

passes=0
failures=0

# check <name> <expected-status> <command...>: run the command, compare its
# exit status with the expectation and tally the outcome. The scripts under
# test refuse with status 1 and reject bad invocation with status 2.
check() {
    name=$1
    want=$2
    shift 2
    set +e
    "$@" >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq "$want" ]; then
        passes=$((passes + 1))
        printf 'ok   %s\n' "$name"
    else
        failures=$((failures + 1))
        printf 'FAIL %s: status %d, expected %d\n' "$name" "$status" "$want"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
}

# expect_in <name> <needle>: the last check's captured output must carry the
# needle, so a refusal is pinned to its reason rather than to any exit code.
expect_in() {
    name=$1
    needle=$2
    if grep -Fq -- "$needle" "$work/last-out"; then
        passes=$((passes + 1))
        printf 'ok   %s\n' "$name"
    else
        failures=$((failures + 1))
        printf 'FAIL %s: output missing %s\n' "$name" "$needle"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
}

echo "== validate_binary.sh =="

write_hex() {
    # write_hex <hex-byte-string>: emit exact fixture bytes without depending
    # on a host scripting language the release container does not guarantee.
    hex=$1
    escaped=
    for ((index = 0; index < ${#hex}; index += 2)); do
        escaped="$escaped\\x${hex:index:2}"
    done
    printf '%b' "$escaped"
}

write_hex_at() {
    hex=$1
    file=$2
    offset=$3
    write_hex "$hex" | dd of="$file" bs=1 seek="$offset" conv=notrunc 2>/dev/null
}

zero_file() {
    dd if=/dev/zero of="$1" bs=1 count="$2" 2>/dev/null
}

file_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

macho_thin() {
    # macho_thin <output> <cputype-hex>: thin Mach-O magic, cputype,
    # executable filetype and padding.
    zero_file "$1" 72
    write_hex_at cffaedfe "$1" 0
    write_hex_at "$2" "$1" 4
    write_hex_at 02000000 "$1" 12
}

fat_macho() {
    # fat_macho <output> <cputype-hex>: big-endian fat header with one
    # slice at offset 128 carrying a valid thin arm64 executable header.
    zero_file "$1" 200
    write_hex_at cafebabe "$1" 0
    write_hex_at 00000001 "$1" 4
    write_hex_at "$2" "$1" 8
    write_hex_at 00000080 "$1" 16
    write_hex_at 00000048 "$1" 20
    write_hex_at cffaedfe "$1" 128
    write_hex_at 0c000001 "$1" 132
    write_hex_at 02000000 "$1" 140
}

fat_macho64() {
    # fat_macho64 <output>: big-endian fat64 header with one arm64 slice at
    # offset 160 carrying a valid thin executable header.
    zero_file "$1" 232
    write_hex_at cafebabf "$1" 0
    write_hex_at 00000001 "$1" 4
    write_hex_at 0100000c "$1" 8
    write_hex_at 00000000000000a0 "$1" 16
    write_hex_at 0000000000000048 "$1" 24
    write_hex_at cffaedfe "$1" 160
    write_hex_at 0c000001 "$1" 164
    write_hex_at 02000000 "$1" 172
}

elf() {
    # elf <output> <type-hex> <machine-hex>: ELF magic, e_type at offset 16,
    # e_machine at offset 18.
    zero_file "$1" 64
    write_hex_at 7f454c46 "$1" 0
    write_hex_at "$2" "$1" 16
    write_hex_at "$3" "$1" 18
}

binaries="$work/binaries"
mkdir -p "$binaries"

macho_thin "$binaries/good-macho" "0c000001"
check "thin arm64 Mach-O accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/good-macho" macos-arm64

macho_thin "$binaries/x86-macho" "07000000"
check "thin x86 Mach-O refused for macos-arm64" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/x86-macho" macos-arm64
expect_in "x86 refusal names arm64" "not arm64"

cp "$binaries/good-macho" "$binaries/object-macho"
write_hex_at 01000000 "$binaries/object-macho" 12
check "thin arm64 object file refused for macos-arm64" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/object-macho" macos-arm64
expect_in "object refusal names executability" "not an executable"

# Fat Mach-O (big-endian): magic cafebabe, one slice whose cputype is arm64.
fat_macho "$binaries/fat-arm64" 0100000c
check "fat Mach-O with arm64 slice accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-arm64" macos-arm64

fat_macho64 "$binaries/fat64-arm64"
check "fat64 Mach-O with arm64 slice accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/fat64-arm64" macos-arm64

fat_macho "$binaries/fat-noarm" 01000007
check "fat Mach-O without arm64 slice refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-noarm" macos-arm64
expect_in "fat refusal names the missing slice" "no arm64 slice"

dd if="$binaries/fat-arm64" of="$binaries/fat-header-only" bs=1 count=128 2>/dev/null
check "fat header without its arm64 slice refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-header-only" macos-arm64
expect_in "missing slice refusal says truncated" "arm64 slice is truncated"

cp "$binaries/fat-arm64" "$binaries/fat-object"
write_hex_at 01000000 "$binaries/fat-object" 140
check "fat arm64 object slice refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-object" macos-arm64
expect_in "fat object refusal names executability" "not an executable"

elf "$binaries/good-x86" "0200" "3e00"
check "x86_64 ELF executable accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/good-x86" linux-x86_64

elf "$binaries/good-arm" "0300" "b700"
check "aarch64 PIE ELF accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/good-arm" linux-aarch64

elf "$binaries/wrong-machine" "0200" "b700"
check "aarch64 ELF refused for linux-x86_64" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/wrong-machine" linux-x86_64
expect_in "machine refusal prints both values" "ELF machine"

elf "$binaries/relocatable" "0100" "3e00"
check "relocatable ELF refused as non-executable" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/relocatable" linux-x86_64
expect_in "type refusal names executability" "not an executable"

printf 'not a binary at all' > "$binaries/text"
check "text file refused for linux-x86_64" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/text" linux-x86_64
expect_in "text refusal names ELF" "not an ELF"

: > "$binaries/empty"
check "empty file refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/empty" linux-x86_64
expect_in "empty refusal says empty" "empty"

check "missing file refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/absent" linux-x86_64
check "unknown platform rejected" 2 \
    bash "$scripts/validate_binary.sh" "$binaries/good-x86" plan9-mips

echo "== validate_runtime_dependencies.sh =="

# Dependency inspection is host-tool based rather than byte-only, so fixture
# readelf and otool implementations supply exact observable output. They stay
# on PATH for the artifact-set checks below, proving that the round-trip
# validation really propagates a Linux runtime-closure refusal.
runtime_tools="$work/runtime-tools"
mkdir -p "$runtime_tools"
cat > "$runtime_tools/readelf" <<'EOF'
#!/bin/bash
mode=${READELF_FIXTURE:-clean}
platform=${READELF_PLATFORM:-linux-x86_64}
case "$platform" in
    linux-aarch64) interpreter=/lib/ld-linux-aarch64.so.1 ;;
    *) interpreter=/lib64/ld-linux-x86-64.so.2 ;;
esac
want_headers=0
for arg in "$@"; do
    [ "$arg" = -l ] && want_headers=1
done

if [ "$want_headers" -eq 1 ]; then
    case "$mode" in
        broken)
            printf '%s\n' 'readelf: not an ELF binary' >&2
            exit 1
            ;;
        static)
            printf '%s\n' \
                'Program Headers:' \
                '  Type           Offset             VirtAddr           PhysAddr'
            ;;
        toolchain-interpreter)
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                '      [Requesting program interpreter: /opt/swift/usr/libexec/ld-linux]'
            ;;
        foreign-interpreter)
            case "$platform" in
                linux-aarch64) foreign=/lib64/ld-linux-x86-64.so.2 ;;
                *) foreign=/lib/ld-linux-aarch64.so.1 ;;
            esac
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                "      [Requesting program interpreter: $foreign]"
            ;;
        duplicate-interpreter)
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                "      [Requesting program interpreter: $interpreter]" \
                "      [Requesting program interpreter: $interpreter]"
            ;;
        unreported-interpreter)
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318'
            ;;
        dynamic-no-interpreter)
            printf '%s\n' \
                'Program Headers:' \
                '  Type           Offset             VirtAddr           PhysAddr'
            ;;
        malformed-interpreter)
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                '      [Requesting program interpreter: /broken-loader'
            ;;
        *)
            printf '%s\n' \
                'Program Headers:' \
                '  INTERP         0x000318 0x0000000000000318 0x0000000000000318' \
                "      [Requesting program interpreter: $interpreter]"
            ;;
    esac
    exit 0
fi

case "$mode" in
    clean|toolchain-interpreter|foreign-interpreter|duplicate-interpreter|unreported-interpreter|malformed-interpreter|dynamic-no-interpreter)
        printf '%s\n' \
            'Dynamic section at offset 0x100 contains 5 entries:' \
            '  Tag        Type                         Name/Value' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libm.so.6]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libstdc++.so.6]'
        ;;
    static)
        printf '%s\n' 'There is no dynamic section in this file.'
        ;;
    swift)
        printf '%s\n' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libswiftCore.so]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]'
        ;;
    foundation)
        printf '%s\n' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libFoundation.so]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libdispatch.so]'
        ;;
    path)
        printf '%s\n' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [/opt/swift/usr/lib/libswiftCore.so]'
        ;;
    rpath)
        printf '%s\n' \
            ' 0x000000000000000f (RPATH)              Library rpath: [/opt/swift/usr/lib/swift/linux]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]'
        ;;
    runpath)
        printf '%s\n' \
            ' 0x000000000000001d (RUNPATH)            Library runpath: [/opt/swift/usr/lib/swift/linux]' \
            ' 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]'
        ;;
    broken)
        printf '%s\n' 'readelf: not an ELF binary' >&2
        exit 1
        ;;
esac
EOF
chmod +x "$runtime_tools/readelf"

cat > "$runtime_tools/otool" <<'EOF'
#!/bin/bash
case "${OTOOL_FIXTURE:-clean}" in
    clean)
        printf '%s\n' "$2:" \
            ' /usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)' \
            ' /System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (compatibility version 300.0.0, current version 1.0.0, weak)' \
            ' /usr/lib/swift/libswiftCore.dylib (compatibility version 0.0.0, current version 0.0.0)'
        ;;
    fat)
        printf '%s\n' "$2 (architecture x86_64):" \
            ' /usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)' \
            "$2 (architecture arm64):" \
            ' /usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)' \
            ' /usr/lib/swift/libswiftCore.dylib (compatibility version 0.0.0, current version 0.0.0)'
        ;;
    homebrew)
        printf '%s\n' "$2:" \
            ' /usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)' \
            ' /opt/homebrew/lib/libbad.dylib (compatibility version 1.0.0, current version 1.0.0)'
        ;;
    rpath)
        printf '%s\n' "$2:" \
            ' @rpath/libbad.dylib (compatibility version 1.0.0, current version 1.0.0)'
        ;;
    broken)
        printf '%s\n' 'otool: not a Mach-O binary' >&2
        exit 1
        ;;
esac
EOF
chmod +x "$runtime_tools/otool"
path_before_runtime_fixtures=$PATH
export PATH="$runtime_tools:$PATH"

runtime_fixture="$work/runtime-fixture"
: > "$runtime_fixture"
runtime_validate() {
    mode=$1
    platform=$2
    env READELF_FIXTURE="$mode" READELF_PLATFORM="$platform" OTOOL_FIXTURE="$mode" \
        bash "$scripts/validate_runtime_dependencies.sh" \
        "$runtime_fixture" "$platform"
}

check "Linux system runtime closure accepted" 0 \
    runtime_validate clean linux-x86_64
check "fully static Linux binary accepted" 0 \
    runtime_validate static linux-aarch64
check "Linux toolchain program interpreter refused" 1 \
    runtime_validate toolchain-interpreter linux-x86_64
expect_in "toolchain interpreter refusal names the non-portable loader" \
    "/opt/swift/usr/libexec/ld-linux"
expect_in "toolchain interpreter refusal names the portable loader" \
    "/lib64/ld-linux-x86-64.so.2"
check "Linux foreign-architecture program interpreter refused" 1 \
    runtime_validate foreign-interpreter linux-aarch64
expect_in "foreign interpreter refusal names the architecture contract" \
    "portable linux-aarch64 system loader"
check "multiple Linux program interpreters refused" 1 \
    runtime_validate duplicate-interpreter linux-x86_64
expect_in "duplicate interpreter refusal says so" \
    "more than one program interpreter"
check "unreported Linux program interpreter refused" 1 \
    runtime_validate unreported-interpreter linux-x86_64
expect_in "unreported interpreter refusal names the count mismatch" \
    "counts disagree"
check "malformed Linux program interpreter report refused" 1 \
    runtime_validate malformed-interpreter linux-x86_64
expect_in "malformed interpreter refusal says parse failed" \
    "could not parse the ELF program interpreter"
check "dynamic Linux binary without an interpreter refused" 1 \
    runtime_validate dynamic-no-interpreter linux-x86_64
expect_in "missing dynamic loader refusal says so" \
    "dynamic dependencies but no program interpreter"
check "Linux Swift runtime dependency refused" 1 \
    runtime_validate swift linux-x86_64
expect_in "Swift runtime refusal names the contract" \
    "depends on Swift toolchain runtime"
check "Linux Foundation runtime dependency refused" 1 \
    runtime_validate foundation linux-aarch64
expect_in "Foundation refusal names the dependency" "libFoundation.so"
check "Linux absolute dependency path refused" 1 \
    runtime_validate path linux-x86_64
expect_in "path refusal names the contract" "non-portable path"
check "Linux RPATH refused" 1 \
    runtime_validate rpath linux-x86_64
expect_in "RPATH refusal names the entry" "RPATH: /opt/swift/usr/lib/swift/linux"
check "Linux RUNPATH refused" 1 \
    runtime_validate runpath linux-aarch64
expect_in "RUNPATH refusal names the contract" "runtime search paths are non-portable"
check "uninspectable Linux binary refused" 1 \
    runtime_validate broken linux-x86_64
expect_in "Linux inspection failure says so" "could not inspect ELF"

check "macOS system runtime closure accepted" 0 \
    runtime_validate clean macos-arm64
check "fat macOS architecture headers are not dependencies" 0 \
    runtime_validate fat macos-arm64
check "macOS Homebrew dependency refused" 1 \
    runtime_validate homebrew macos-arm64
expect_in "Homebrew refusal names the dependency" "/opt/homebrew/lib/libbad.dylib"
check "macOS rpath dependency refused" 1 \
    runtime_validate rpath macos-arm64
expect_in "rpath refusal names the dependency" "@rpath/libbad.dylib"
check "uninspectable macOS binary refused" 1 \
    runtime_validate broken macos-arm64
expect_in "macOS inspection failure says so" "could not inspect Mach-O"
check "runtime validation rejects an unknown platform" 2 \
    bash "$scripts/validate_runtime_dependencies.sh" "$runtime_fixture" plan9-mips
check "runtime validation refuses a missing file" 1 \
    bash "$scripts/validate_runtime_dependencies.sh" "$work/absent-runtime" linux-x86_64

echo "== check_macos_toolchain.sh =="

# The workflow runs this check only on macOS, but the behavior under test is
# the active toolchain contract rather than the host platform. A fixture
# xcodebuild supplies exact output, including failure, so the accepting and
# refusing paths run in the Linux release container as well.
cat > "$runtime_tools/xcodebuild" <<'EOF'
#!/bin/bash
case "${XCODEBUILD_FIXTURE:-good}" in
    good)
        printf '%s\n' 'Xcode 27.1' 'Build version 27A100'
        ;;
    exact)
        printf '%s\n' 'Xcode 27' 'Build version 27A100'
        ;;
    wrong)
        printf '%s\n' 'Xcode 26.4' 'Build version 26A100'
        ;;
    malformed)
        printf '%s\n' 'not an Xcode version report'
        ;;
    broken)
        printf '%s\n' 'xcodebuild: error: unable to resolve active developer directory' >&2
        exit 1
        ;;
esac
EOF
chmod +x "$runtime_tools/xcodebuild"

toolchain_validate() {
    mode=$1
    env XCODEBUILD_FIXTURE="$mode" \
        bash "$scripts/check_macos_toolchain.sh"
}

check "Xcode 27.x toolchain accepted" 0 \
    toolchain_validate good
check "exact Xcode 27 toolchain accepted" 0 \
    toolchain_validate exact
check "Xcode 26 toolchain refused" 1 \
    toolchain_validate wrong
expect_in "wrong toolchain refusal names Xcode 27" "not Xcode 27"
check "malformed toolchain version refused" 1 \
    toolchain_validate malformed
check "unusable toolchain refused" 1 \
    toolchain_validate broken
expect_in "toolchain failure says xcodebuild failed" "xcodebuild -version failed"
check "toolchain validation rejects arguments" 2 \
    bash "$scripts/check_macos_toolchain.sh" unexpected

echo "== check_linux_toolchain.sh =="

# Linux release evidence has the same active-toolchain contract as macOS,
# even though the workflow reaches it through a pinned container image rather
# than xcodebuild. Fixture output exercises the acceptance and refusal paths
# on every host the automation suite itself runs on.
linux_toolchain_tools="$work/linux-toolchain-tools"
mkdir -p "$linux_toolchain_tools"
cat > "$linux_toolchain_tools/swift" <<'EOF'
#!/bin/bash
case "${SWIFT_LINUX_FIXTURE:-good}" in
    good)
        printf '%s\n' \
            'Swift version 6.4.2 (swift-6.4.2-RELEASE)' \
            'Target: x86_64-unknown-linux-gnu'
        ;;
    noisy)
        printf '%s\n' \
            'warning: host toolchain detail before the version report' \
            'Swift version 6.4.2 (swift-6.4.2-RELEASE)' \
            'Target: aarch64-unknown-linux-gnu'
        ;;
    wrong)
        printf '%s\n' \
            'Swift version 6.4.1 (swift-6.4.1-RELEASE)' \
            'Target: x86_64-unknown-linux-gnu'
        ;;
    darwin)
        printf '%s\n' \
            'Swift version 6.4.2 (swift-6.4.2-RELEASE)' \
            'Target: arm64-apple-macosx26.0'
        ;;
    malformed)
        printf '%s\n' 'not a Swift version report'
        ;;
    broken)
        printf '%s\n' 'swift: error: unable to load the toolchain' >&2
        exit 1
        ;;
esac
EOF
chmod +x "$linux_toolchain_tools/swift"

linux_toolchain_validate() {
    mode=$1
    env PATH="$linux_toolchain_tools:$path_before_runtime_fixtures" \
        SWIFT_LINUX_FIXTURE="$mode" \
        bash "$scripts/check_linux_toolchain.sh"
}

check "Swift 6.4.2 Linux toolchain accepted" 0 \
    linux_toolchain_validate good
check "toolchain warning before version report accepted" 0 \
    linux_toolchain_validate noisy
check "Swift 6.4.1 toolchain refused" 1 \
    linux_toolchain_validate wrong
expect_in "wrong Linux toolchain refusal names Swift 6.4.2" "not Swift 6.4.2"
check "Darwin-target toolchain refused for Linux evidence" 1 \
    linux_toolchain_validate darwin
expect_in "Darwin toolchain refusal names Linux" "does not target Linux"
check "malformed Swift version report refused" 1 \
    linux_toolchain_validate malformed
check "unusable Swift toolchain refused" 1 \
    linux_toolchain_validate broken
expect_in "Swift toolchain failure says so" "swift --version failed"
check "Linux toolchain validation rejects arguments" 2 \
    bash "$scripts/check_linux_toolchain.sh" unexpected

echo "== install_cairn_fuse_headers.sh =="

# Ubuntu's archive is outside the tagged checkout, so the installer must
# absorb one transient package-service failure without turning it into a
# release verdict. The fixture apt-get is stateful across invocations and
# records only the operation verb; RELEASE_RETRY_BACKOFF=0 keeps the retry
# immediate while preserving the production script's backoff path.
apt_tools="$work/apt-tools"
mkdir -p "$apt_tools"
apt_log="$work/apt-log"
apt_state="$work/apt-state"
cat > "$apt_tools/apt-get" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >> "$APT_FIXTURE_LOG"
count=0
if [ -f "$APT_FIXTURE_STATE" ]; then
    count=$(cat "$APT_FIXTURE_STATE")
fi
count=$((count + 1))
printf '%s\n' "$count" > "$APT_FIXTURE_STATE"
case "${APT_FIXTURE_MODE:-good}" in
    good)
        exit 0
        ;;
    install-flaky)
        if [ "$1" = install ] && [ "$count" -eq 2 ]; then
            echo "temporary archive failure" >&2
            exit 1
        fi
        exit 0
        ;;
    update-flaky)
        if [ "$1" = update ] && [ "$count" -eq 1 ]; then
            echo "temporary mirror failure" >&2
            exit 1
        fi
        exit 0
        ;;
    broken)
        if [ "$1" = install ]; then
            echo "permanent package failure" >&2
            exit 1
        fi
        exit 0
        ;;
esac
EOF
chmod +x "$apt_tools/apt-get"

apt_install() {
    mode=$1
    : > "$apt_log"
    rm -f "$apt_state"
    env PATH="$apt_tools:$path_before_runtime_fixtures" \
        APT_FIXTURE_MODE="$mode" APT_FIXTURE_LOG="$apt_log" \
        APT_FIXTURE_STATE="$apt_state" RELEASE_RETRY_BACKOFF=0 \
        bash "$scripts/install_cairn_fuse_headers.sh"
}

check "FUSE headers install without retry on first success" 0 \
    apt_install good
printf 'update\ninstall\n' > "$work/apt-expected"
check "successful installation runs update then install once" 0 \
    cmp "$work/apt-expected" "$apt_log"

check "dropped install response retries the whole package pair" 0 \
    apt_install install-flaky
expect_in "install retry is reported" "after one retry"
printf 'update\ninstall\nupdate\ninstall\n' > "$work/apt-expected"
check "install retry repeats update before install" 0 \
    cmp "$work/apt-expected" "$apt_log"

check "dropped update response retries the whole package pair" 0 \
    apt_install update-flaky
printf 'update\nupdate\ninstall\n' > "$work/apt-expected"
check "update retry completes the pair in order" 0 \
    cmp "$work/apt-expected" "$apt_log"

check "persistent package failure refuses after one retry" 1 \
    apt_install broken
expect_in "persistent package failure names both attempts" "after two attempts"
printf 'update\ninstall\nupdate\ninstall\n' > "$work/apt-expected"
check "persistent failure does not retry forever" 0 \
    cmp "$work/apt-expected" "$apt_log"
check "FUSE header installation rejects arguments" 2 \
    bash "$scripts/install_cairn_fuse_headers.sh" unexpected

echo "== check_release_tag.sh =="

# A local bare remote plus a client clone: ls-remote resolves `origin`
# exactly as the workflow does, without touching a network.
remote="$work/remote.git"
git init -q --bare "$remote"
client="$work/client"
git clone -q "$remote" "$client" 2>/dev/null
git -C "$client" config user.email fixture@example.invalid
git -C "$client" config user.name fixture
git -C "$client" commit -q --allow-empty -m first
first_commit=$(git -C "$client" rev-parse HEAD)
git -C "$client" commit -q --allow-empty -m second
second_commit=$(git -C "$client" rev-parse HEAD)
git -C "$client" push -q origin HEAD:main 2>/dev/null

tag_state_output="$work/tag-state-output"
check "absent tag accepted" 0 \
    bash -c "cd '$client' && rm -f '$tag_state_output' && EMIT_TAG_STATE=1 GITHUB_OUTPUT='$tag_state_output' bash '$scripts/check_release_tag.sh' pkg-1.0.0 '$first_commit'"
expect_in "absent tag says so" "does not exist yet"
check "absent tag records the plan-time state" 0 \
    grep -Fqx 'state=absent' "$tag_state_output"

git -C "$client" tag pkg-1.0.0 "$first_commit"
git -C "$client" push -q origin refs/tags/pkg-1.0.0 2>/dev/null
check "lightweight tag at this commit accepted" 0 \
    bash -c "cd '$client' && rm -f '$tag_state_output' && EMIT_TAG_STATE=1 GITHUB_OUTPUT='$tag_state_output' bash '$scripts/check_release_tag.sh' pkg-1.0.0 '$first_commit'"
expect_in "matching tag is resumable" "resumable"
check "matching tag records the plan-time state" 0 \
    grep -Fqx 'state=matching' "$tag_state_output"

check "lightweight tag at other commit refused" 1 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-1.0.0 '$second_commit'"
expect_in "conflict names both commits" "not $second_commit"

git -C "$client" tag -a pkg-2.0.0 -m annotated "$first_commit"
git -C "$client" push -q origin refs/tags/pkg-2.0.0 2>/dev/null
check "annotated tag at this commit accepted through peeling" 0 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-2.0.0 '$first_commit'"
check "annotated tag at other commit refused" 1 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-2.0.0 '$second_commit'"

# An unreachable remote must fail rather than guess the tag state.
git -C "$client" remote set-url origin "$work/does-not-exist.git"
check "unreachable remote fails the check" 1 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-3.0.0 '$first_commit'"
expect_in "unreachable remote says so" "could not check"

echo "== prepare_release_notes.sh =="

notes_root="$work/notes-checkout"
mkdir -p "$notes_root/tessera-packages/tarwin/packaging" \
         "$notes_root/infrastructure/meshscale"
cat > "$notes_root/tessera-packages/tarwin/TARWIN-CHANGES.md" <<'EOF'
# Tarwin changes

## 26.11.4

- packed the train
- validated the media

## 26.11.3
EOF

check "Tarwin train notes prepared for a matching tag" 0 \
    bash -c "cd '$notes_root' && bash '$scripts/prepare_release_notes.sh' \
        tessera-packages/tarwin/packaging packaging-26.11.4 \
        '$work/train-notes.md' 'https://example.invalid/blob/abc'"
[ -f "$work/train-notes.md" ]
if grep -Fq '## 26.11.4' "$work/train-notes.md" \
    && grep -Fq 'TARWIN-CHANGES.md#26114' "$work/train-notes.md"; then
    passes=$((passes + 1))
    echo "ok   train notes cite the versioned anchor"
else
    failures=$((failures + 1))
    echo "FAIL train notes cite the versioned anchor"
    sed 's/^/     | /' "$work/train-notes.md" | head -5
fi

check "tag without a train section refused" 1 \
    bash -c "cd '$notes_root' && bash '$scripts/prepare_release_notes.sh' \
        tessera-packages/tarwin/packaging packaging-26.11.9 \
        '$work/none.md' 'https://example.invalid/blob/abc'"
expect_in "missing section names the section" "no train section '26.11.9'"

check "empty train section refused" 1 \
    bash -c "cd '$notes_root' && bash '$scripts/prepare_release_notes.sh' \
        tessera-packages/tarwin/packaging packaging-26.11.3 \
        '$work/none.md' 'https://example.invalid/blob/abc'"
expect_in "empty section says empty" "is empty"

check "tag with no version at all refused" 1 \
    bash -c "cd '$notes_root' && bash '$scripts/prepare_release_notes.sh' \
        tessera-packages/tarwin/packaging packaging-latest \
        '$work/none.md' 'https://example.invalid/blob/abc'"

echo 'meshscale release notes' > "$notes_root/infrastructure/meshscale/RELEASE.md"
check "stored RELEASE.md copied for a plain package" 0 \
    bash -c "cd '$notes_root' && bash '$scripts/prepare_release_notes.sh' \
        infrastructure/meshscale meshscale-26.11.4 \
        '$work/stored-notes.md' 'https://example.invalid/blob/abc'"
if [ "$(cat "$work/stored-notes.md")" = 'meshscale release notes' ]; then
    passes=$((passes + 1))
    echo "ok   stored notes copied verbatim"
else
    failures=$((failures + 1))
    echo "FAIL stored notes copied verbatim"
fi

mkdir -p "$notes_root/apps/kcode"
check "package without notes passes with no output file" 0 \
    bash -c "cd '$notes_root' && rm -f '$work/gen.md' && \
        bash '$scripts/prepare_release_notes.sh' \
        apps/kcode kcode-26.11.4 '$work/gen.md' 'https://example.invalid/blob/abc' \
        && [ ! -f '$work/gen.md' ]"

echo "== run_release_validation.sh =="

# A fake swift on PATH prints a canned test log, so the summary parser is
# exercised exactly as Swift Testing and XCTest emit it without compiling
# anything. The fixture package only needs a Package.swift to exist.
fakebin="$work/fakebin"
mkdir -p "$fakebin" "$work/fakepkg"
printf '// fixture\n' > "$work/fakepkg/Package.swift"
cat > "$fakebin/swift" <<'EOF'
#!/bin/bash
# The validation script must test the release configuration it publishes and
# force a portable console transcript before trusting it as evidence. Emit no
# summary at all when either contract is missing, which the parser correctly
# rejects.
if [ "$#" -lt 4 ] || [ "$1" != test ] || [ "$2" != -c ] || [ "$3" != release ]; then
    echo "validation did not use the release test configuration"
    exit 0
fi
if [ "${NO_COLOR:-}" != 1 ] || [ "${TERM:-}" != dumb ] ||
    [ "${SWT_SF_SYMBOLS_ENABLED:-}" != 0 ] ||
    [ "${SWT_ENABLE_EXPERIMENTAL_CONSOLE_OUTPUT:-}" != 0 ]; then
    echo "uncontrolled Swift Testing console environment"
    exit 0
fi
cat "$FAKE_TEST_LOG"
exit "${FAKE_TEST_STATUS:-0}"
EOF
chmod +x "$fakebin/swift"

run_validation() {
    log=$1
    name=$2
    want=$3
    set +e
    (cd "$work/fakepkg" && PATH="$fakebin:$PATH" \
        FAKE_TEST_LOG="$work/logs/$log" \
        bash "$scripts/run_release_validation.sh" . SomeFilter) \
        >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq "$want" ]; then
        passes=$((passes + 1))
        printf 'ok   %s\n' "$name"
    else
        failures=$((failures + 1))
        printf 'FAIL %s: status %d, expected %d\n' "$name" "$status" "$want"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
}

mkdir -p "$work/logs"
cat > "$work/logs/testing-pass" <<'EOF'
◇ Test run started.
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-pass "Swift Testing passing run accepted" 0

cat > "$work/logs/testing-zero" <<'EOF'
◇ Test run started.
✔ Test run with 0 tests passed after 0.001 seconds.
EOF
run_validation testing-zero "zero matched tests rejected" 1
expect_in "zero match says so" "matched zero tests"

cat > "$work/logs/testing-skipped" <<'EOF'
◇ Test run started.
➜ Test something() skipped
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-skipped "skipped test rejected" 1
expect_in "skip refusal says skipped" "skipped or cancelled"

cat > "$work/logs/testing-skipped-suite" <<'EOF'
◇ Test run started.
➜ Suite ReleaseContractTests skipped: "fixture skip"
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-skipped-suite "skipped suite rejected" 1
expect_in "suite refusal says skipped" "skipped or cancelled"

cat > "$work/logs/testing-cancelled" <<'EOF'
◇ Test run started.
➜ Test networkProbe() was cancelled after 0.003 seconds.
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-cancelled "cancelled test rejected" 1
expect_in "cancellation refusal says cancelled" "skipped or cancelled"

cat > "$work/logs/testing-known" <<'EOF'
◇ Test run started.
━ Test broken() passed after 0.001 seconds with 1 known issue.
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-known "known issue rejected" 1

cat > "$work/logs/testing-known-suite" <<'EOF'
◇ Test run started.
━ Suite ReleaseContractTests passed after 0.001 seconds with 2 known issues.
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds.
EOF
run_validation testing-known-suite "suite known issue rejected" 1

cat > "$work/logs/testing-warning" <<'EOF'
◇ Test run started.
⚠︎ Test probe() recorded a warning at probe.swift:4:3: Expectation failed.
✔ Test run with 7 tests in 1 suite passed after 0.003 seconds with 1 warning.
EOF
run_validation testing-warning "warning issue rejected" 1
expect_in "warning refusal says so" "warning issue"

cat > "$work/logs/xctest-pass" <<'EOF'
Test Suite 'All tests' passed.
	 Executed 12 tests, with 0 failures (0 unexpected) in 0.01 (0.01) seconds
EOF
run_validation xctest-pass "XCTest passing run accepted" 0

cat > "$work/logs/xctest-zero" <<'EOF'
Test Suite 'All tests' passed.
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds
EOF
run_validation xctest-zero "XCTest zero tests rejected" 1

cat > "$work/logs/no-summary" <<'EOF'
some output without any summary line at all
EOF
run_validation no-summary "missing summary rejected" 1
expect_in "missing summary says so" "no test-count summary"

echo "== gate_release_results.sh =="

# The gate is the only thing standing between a failed, cancelled or
# silently skipped upstream leg and a partial publication, because the
# release job runs with `if: always()`. Each pin below exercises one
# combination of job results and planned matrices.
gate() {
    env PLAN="$1" VALIDATE_LINUX="$2" VALIDATE_MACOS="$3" \
        MACOS="$4" MACOS_MATRIX="$5" LINUX="$6" LINUX_MATRIX="$7" \
        bash "$scripts/gate_release_results.sh"
}

check "all-green release passes the gate" 0 \
    gate success success success success '["bin"]' success '["bin"]'
expect_in "green gate says so" "completed as planned"

check "Linux-only GitHub release passes without macOS jobs" 0 \
    env PLAN=success VALIDATE_LINUX=success LINUX=success LINUX_MATRIX='["bin"]' \
    bash "$scripts/gate_release_results.sh"

check "empty matrices may skip both build legs" 0 \
    gate success success success skipped '[]' skipped '[]'

check "failed plan refuses publication" 1 \
    gate failure success success success '["bin"]' success '["bin"]'
expect_in "plan failure is the refusal reason" "plan:failure"

check "failed validation refuses publication" 1 \
    gate success failure success success '["bin"]' success '["bin"]'

check "skipped validation refuses publication" 1 \
    gate success skipped success success '["bin"]' success '["bin"]'

check "skipped non-empty macOS matrix refuses publication" 1 \
    gate success success success skipped '["bin"]' success '["bin"]'
expect_in "inappropriate skip is named" "skipped despite a non-empty matrix"

check "skipped non-empty Linux matrix refuses publication" 1 \
    gate success success success success '["bin"]' skipped '["bin"]'

check "cancelled build leg refuses publication" 1 \
    gate success success success cancelled '["bin"]' success '["bin"]'

check "failed Linux leg refuses publication" 1 \
    gate success success success success '["bin"]' failure '["bin"]'

check "empty-matrix skip on one side still requires the other" 1 \
    gate success success success skipped '[]' failure '["bin"]'

echo "== check_release_artifacts.sh =="

# Fixture binaries reuse the validate_binary.sh fabricators above: the
# artifact-set check must accept exactly the planned set and refuse missing,
# extra, corrupt or unplanned content alike.
artifact_dist="$work/artifact-dist"
mkdir -p "$artifact_dist"

write_builder_digest() {
    artifact=$1
    printf '%s  %s\n' "$(file_sha256 "$artifact_dist/$artifact")" "$artifact" \
        > "$artifact_dist/$artifact.sha256"
}

write_builder_digests() {
    write_builder_digest tool-macos-arm64
    write_builder_digest tool-linux-x86_64
}

macho_thin "$artifact_dist/tool-macos-arm64" "0c000001"
elf "$artifact_dist/tool-linux-x86_64" "0200" "3e00"
write_builder_digests
chmod -x "$artifact_dist/tool-linux-x86_64"
pair_json='["tool-macos-arm64","tool-linux-x86_64"]'

check "exact planned artifact set accepted" 0 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
if [ -f "$artifact_dist/checksums.txt" ] \
    && grep -Fq 'tool-macos-arm64' "$artifact_dist/checksums.txt" \
    && grep -Fq 'tool-linux-x86_64' "$artifact_dist/checksums.txt"; then
    passes=$((passes + 1))
    echo "ok   checksums.txt covers every artifact"
else
    failures=$((failures + 1))
    echo "FAIL checksums.txt covers every artifact"
fi
if [ -x "$artifact_dist/tool-linux-x86_64" ]; then
    passes=$((passes + 1))
    echo "ok   executable bit restored after the artifact round-trip"
else
    failures=$((failures + 1))
    echo "FAIL executable bit restored after the artifact round-trip"
fi
if [ ! -e "$artifact_dist/tool-macos-arm64.sha256" ] \
    && [ ! -e "$artifact_dist/tool-linux-x86_64.sha256" ] \
    && ! grep -Fq '.sha256' "$artifact_dist/checksums.txt"; then
    passes=$((passes + 1))
    echo "ok   builder digest sidecars leave the publication set"
else
    failures=$((failures + 1))
    echo "FAIL builder digest sidecars leave the publication set"
fi

# The accepted fixture is now polluted by its own checksums.txt; rebuild a
# clean dist for every refusal case so only the pinned defect is present.
refuse_dist() {
    rm -rf "$artifact_dist"
    mkdir -p "$artifact_dist"
    macho_thin "$artifact_dist/tool-macos-arm64" "0c000001"
    elf "$artifact_dist/tool-linux-x86_64" "0200" "3e00"
    write_builder_digests
}

refuse_dist
rm "$artifact_dist/tool-linux-x86_64"
check "missing planned artifact refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "missing artifact is named" "missing planned artifact"

refuse_dist
elf "$artifact_dist/extra-linux-aarch64" "0200" "b700"
check "unplanned extra artifact refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "count mismatch is reported" "does not match planned count"

refuse_dist
rm "$artifact_dist/tool-linux-x86_64.sha256"
check "missing builder digest refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "missing digest is named" "missing builder digest"

refuse_dist
printf 'not a digest\n' > "$artifact_dist/tool-linux-x86_64.sha256"
check "malformed builder digest refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "malformed digest says so" "malformed or bound to another artifact"

refuse_dist
printf '%s  %s\n' \
    0000000000000000000000000000000000000000000000000000000000000000 \
    tool-linux-x86_64 > "$artifact_dist/tool-linux-x86_64.sha256"
check "artifact differing from its builder digest refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "digest mismatch says so" "does not match builder digest"

refuse_dist
printf '%s  %s\n' "$(file_sha256 "$artifact_dist/tool-linux-x86_64")" \
    tool-macos-arm64 > "$artifact_dist/tool-linux-x86_64.sha256"
check "builder digest bound to another artifact refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "wrong binding says so" "malformed or bound to another artifact"

refuse_dist
printf 'not a binary' > "$artifact_dist/tool-linux-x86_64"
check "transfer-corrupt artifact refused before content validation" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "transfer corruption names digest mismatch" "does not match builder digest"
write_builder_digest tool-linux-x86_64
check "corrupt artifact refused by content revalidation" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "corruption refusal names ELF" "not an ELF"

refuse_dist
check "toolchain-dependent artifact refused after the round-trip" 1 \
    env READELF_FIXTURE=swift \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" "$pair_json"
expect_in "round-trip runtime refusal names the contract" \
    "depends on Swift toolchain runtime"

refuse_dist
check "empty plan refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" '[]'
expect_in "empty plan says so" "promised no binaries"

check "non-portable planned artifact name refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" \
    '["../tool-linux-x86_64"]'
expect_in "portable-name refusal says so" "portable artifact contract"

refuse_dist
mv "$artifact_dist/tool-linux-x86_64" "$artifact_dist/tool-linux-armv7"
rm "$artifact_dist/tool-linux-x86_64.sha256"
write_builder_digest tool-linux-armv7
check "artifact without a known platform suffix refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$artifact_dist" \
    '["tool-macos-arm64","tool-linux-armv7"]'
expect_in "unknown platform is named" "no known platform"

check "missing dist directory refused" 1 \
    bash "$scripts/check_release_artifacts.sh" "$work/no-such-dist" "$pair_json"

echo "== verify_reproducible_build.sh input hardening =="

# The reproducibility proof itself takes two full release builds, so the
# harness covers the refusal paths that decide whether those builds ever
# mean anything: bad invocations, path traversal and a dependency closure
# that omits the release package must all be rejected before any compile.
make_repro_checkout() {
    checkout=$1
    mkdir -p "$checkout/some/pkg"
    printf '// fixture\n' > "$checkout/some/pkg/Package.swift"
    printf 'first mtime witness\n' > "$checkout/some/pkg/mtime-a"
    printf 'second mtime witness\n' > "$checkout/some/pkg/mtime-b"
    printf 'ordering coverage witness\n' > "$checkout/some/pkg/mtime-c"
    # These attributes make git archive an incorrect witness for the fixture:
    # it would rewrite the committed LF bytes as CRLF and omit the export-
    # ignored file or substitute a placeholder. The release proof must
    # materialise exactly what the tag carries regardless of those attributes.
    printf 'attribute line ending witness\n' > "$checkout/some/pkg/eol-witness"
    printf 'export ignored witness\n' > "$checkout/some/pkg/export-ignored-witness"
    printf 'substitution $Format:%%H$ witness\n' \
        > "$checkout/some/pkg/subst-witness"
    # Build-plugin inputs can be files beside the package closure rather
    # than package roots themselves. Keep this one outside some/pkg so only
    # an explicit RELEASE_PATHS entry can export it.
    printf 'train record input\n' > "$checkout/some/TARWIN-CHANGES.md"
    printf 'eol-witness text eol=crlf\nexport-ignored-witness export-ignore\nsubst-witness export-subst\n' \
        > "$checkout/some/pkg/.gitattributes"
    git init -q "$checkout"
    git -C "$checkout" config user.email fixture@example.invalid
    git -C "$checkout" config user.name fixture
    git -C "$checkout" add some/pkg/Package.swift \
        some/pkg/mtime-a some/pkg/mtime-b some/pkg/mtime-c \
        some/pkg/eol-witness \
        some/pkg/export-ignored-witness some/pkg/subst-witness \
        some/pkg/.gitattributes some/TARWIN-CHANGES.md 2>/dev/null
    git -C "$checkout" commit -q -m fixture
}

repro="$work/repro-checkout"
make_repro_checkout "$repro"

check "missing arguments rejected as usage" 2 \
    bash -c "cd '$repro' && bash '$scripts/verify_reproducible_build.sh' some/pkg"

check "missing RELEASE_PATHS rejected as usage" 2 \
    bash -c "cd '$repro' && bash '$scripts/verify_reproducible_build.sh' some/pkg product"

check "absolute package path rejected" 2 \
    bash -c "cd '$repro' && RELEASE_PATHS=some/pkg \
        bash '$scripts/verify_reproducible_build.sh' /etc/passwd product"

check "path traversal in package rejected" 2 \
    bash -c "cd '$repro' && RELEASE_PATHS=some/pkg \
        bash '$scripts/verify_reproducible_build.sh' ../outside product"

check "path traversal in RELEASE_PATHS rejected" 2 \
    bash -c "cd '$repro' && RELEASE_PATHS='some/pkg
../../escape' bash '$scripts/verify_reproducible_build.sh' some/pkg product"

check "closure without the release package rejected" 2 \
    bash -c "cd '$repro' && RELEASE_PATHS='languages/kmir' \
        bash '$scripts/verify_reproducible_build.sh' some/pkg product"

check "package missing from the checkout refused" 1 \
    bash -c "cd '$repro' && RELEASE_PATHS='absent/pkg' \
        bash '$scripts/verify_reproducible_build.sh' absent/pkg product"

# Exercise the complete reproducibility proof without two real compilation
# runs: this fake SwiftPM driver writes the product byte stream according to
# the fixture product name, so the scrubbed build environment cannot swallow
# the harness control channel. A host-detail-sensitive stream must fail the
# proof, which is what keeps the verifier from passing merely because both
# builds shared one runner's HOME, user name, locale and timezone.
reprobin="$work/reprobin"
mkdir -p "$reprobin"
cat > "$reprobin/swift" <<'EOF'
#!/bin/bash
set -euo pipefail

original_args=$*
show_path=0
product=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --show-bin-path)
            show_path=1
            ;;
        --product)
            shift
            product=${1:-}
            ;;
    esac
    shift || break
done

if [ "$show_path" -eq 1 ]; then
    printf '%s\n' "$PWD/.build/release"
    exit 0
fi

[ -n "$product" ] || exit 2
mkdir -p .build/release
case "$product" in
    constant)
        printf 'reproducible fixture binary\n'
        ;;
    arguments)
        printf 'args=%s\n' "$original_args"
        ;;
    home)
        printf 'home=%s\n' "$HOME"
        ;;
    environment)
        printf 'user=%s tz=%s locale=%s\n' \
            "${USER:-}" "${TZ:-}" "${LC_ALL:-${LANG:-}}"
        ;;
    path)
        printf 'path=%s\n' "$PWD"
        ;;
    pathvar)
        printf 'pathvar=%s\n' "$PATH"
        ;;
    timestamp)
        printf 'sde=%s zero=%s\n' \
            "${SOURCE_DATE_EPOCH:-missing}" "${ZERO_AR_DATE:-missing}"
        ;;
    source-mtime)
        if [ mtime-a -nt mtime-b ]; then
            printf 'mtime-order=a-newer\n'
        elif [ mtime-a -ot mtime-b ]; then
            printf 'mtime-order=a-older\n'
        else
            printf 'mtime-order=same\n'
        fi
        ;;
    source-mtime-ordering)
        if [ mtime-a -nt mtime-c ]; then
            printf 'mtime-ordering=a-newer-than-c\n'
        elif [ mtime-a -ot mtime-c ]; then
            printf 'mtime-ordering=a-older-than-c\n'
        else
            printf 'mtime-ordering=same\n'
        fi
        ;;
    inherited)
        printf 'inherited=%s\n' "${UNCONTROLLED_CI_VALUE:-missing}"
        ;;
    eol-witness)
        cat eol-witness
        ;;
    export-ignored-witness)
        cat export-ignored-witness
        ;;
    subst-witness)
        cat subst-witness
        ;;
    plugin-input)
        cat ../TARWIN-CHANGES.md
        ;;
    *)
        exit 2
        ;;
esac > ".build/release/$product"
EOF
chmod +x "$reprobin/swift"
# Platform selection in the script under test is a real observable behavior:
# Linux artifacts must not carry the release container's private Swift
# standard-library installation as a runtime dependency. A fake uname lets
# the fixture exercise that Linux branch on every host the harness itself
# runs on.
cat > "$reprobin/uname" <<'EOF'
#!/bin/bash
if [ "${1:-}" = -s ] && [ -n "${FAKE_UNAME_LINUX:-}" ]; then
    printf 'Linux\n'
else
    printf 'Darwin\n'
fi
EOF
chmod +x "$reprobin/uname"

run_repro() {
    mode=$1
    output=$2
    checkout=${3:-$repro}
    fake_linux=${4:-}
    paths=${5:-some/pkg}
    (cd "$checkout" && PATH="$reprobin:$PATH" \
        UNCONTROLLED_CI_VALUE=runner-detail FAKE_UNAME_LINUX="$fake_linux" \
        RELEASE_PATHS="$paths" \
        bash "$scripts/verify_reproducible_build.sh" \
        some/pkg "$mode" "$output")
}

check "constant independent builds accepted" 0 \
    run_repro constant "$work/repro-constant"
expect_in "accepted proof says reproducible" "is reproducible"
check "verified binary copied to its output" 0 \
    test -f "$work/repro-constant"
printf '%s  %s\n' "$(file_sha256 "$work/repro-constant")" repro-constant \
    > "$work/repro-constant.expected-sha256"
check "builder digest sidecar binds the staged bytes to their artifact name" 0 \
    cmp -s "$work/repro-constant.expected-sha256" "$work/repro-constant.sha256"

check "attribute-transforming export still builds reproducibly" 0 \
    run_repro eol-witness "$work/repro-eol-witness"
printf 'attribute line ending witness\n' > "$work/repro-eol-witness.expected"
check "release export preserves committed LF bytes despite eol attributes" 0 \
    cmp -s "$work/repro-eol-witness.expected" "$work/repro-eol-witness"

check "export-ignored committed input still builds reproducibly" 0 \
    run_repro export-ignored-witness "$work/repro-export-ignored-witness"
printf 'export ignored witness\n' > "$work/repro-export-ignored-witness.expected"
check "release export carries files git archive would omit" 0 \
    cmp -s "$work/repro-export-ignored-witness.expected" \
    "$work/repro-export-ignored-witness"

check "export-substituted committed input still builds reproducibly" 0 \
    run_repro subst-witness "$work/repro-subst-witness"
printf 'substitution $Format:%%H$ witness\n' \
    > "$work/repro-subst-witness.expected"
check "release export preserves export-subst placeholders byte-exactly" 0 \
    cmp -s "$work/repro-subst-witness.expected" "$work/repro-subst-witness"

check "individual plugin input file export builds reproducibly" 0 \
    run_repro plugin-input "$work/repro-plugin-input" "$repro" '' \
        'some/pkg
some/TARWIN-CHANGES.md'
printf 'train record input\n' > "$work/repro-plugin-input.expected"
check "release export carries the exact plugin input file bytes" 0 \
    cmp -s "$work/repro-plugin-input.expected" "$work/repro-plugin-input"

check "Linux-shaped reproducible build accepted" 0 \
    run_repro arguments "$work/repro-arguments" "$repro" linux
check "Linux release build statically links the Swift standard library" 0 \
    grep -Fq -- '--static-swift-stdlib' "$work/repro-arguments"

commit_time=$(git -C "$repro" show -s --format=%ct HEAD)
check "timestamp-aware builds use the commit time" 0 \
    run_repro timestamp "$work/repro-timestamp"
check "commit and archive timestamp controls reach the build" 0 \
    grep -Fx "sde=$commit_time zero=1" "$work/repro-timestamp"

check "uncontrolled runner variables are scrubbed" 0 \
    run_repro inherited "$work/repro-inherited"
check "scrubbed runner variable does not reach the build" 0 \
    grep -Fx "inherited=missing" "$work/repro-inherited"

check "embedded home path rejected" 1 \
    run_repro home "$work/repro-home"
expect_in "home refusal names reproducibility" "not reproducible"

check "host-environment embedding rejected" 1 \
    run_repro environment "$work/repro-environment"
expect_in "environment refusal names reproducibility" "not reproducible"

check "checkout-path embedding rejected" 1 \
    run_repro path "$work/repro-path"
expect_in "path refusal names reproducibility" "not reproducible"

check "inherited PATH embedding rejected" 1 \
    run_repro pathvar "$work/repro-pathvar"
expect_in "PATH refusal names reproducibility" "not reproducible"

# Archive extraction would otherwise give both independent exports the same
# extraction-time timestamps. The two passes must reverse the complete input
# ordering deterministically, not merely perturb timestamps randomly: a/c is
# a pair a small bucketed permutation can leave in the same order in both
# passes, so a product sensitive to either pair must be caught instead of
# passing CI and diverging for anyone who checks the tag out normally.
check "source mtime embedding rejected" 1 \
    run_repro source-mtime "$work/repro-source-mtime"
expect_in "mtime refusal names reproducibility" "not reproducible"

check "input mtime ordering embedding rejected" 1 \
    run_repro source-mtime-ordering "$work/repro-source-mtime-ordering"
expect_in "mtime ordering refusal names reproducibility" "not reproducible"

# Neither fixture ever exists as a filesystem link: the entries are written
# straight into the temporary repository index. That keeps the harness itself
# free of links while proving the release export refuses the committed object
# types that can carry source from outside the tag.
link_repro="$work/repro-link-checkout"
make_repro_checkout "$link_repro"
link_object=$(printf '../outside-source' \
    | git -C "$link_repro" hash-object -w --stdin)
git -C "$link_repro" update-index --add \
    --cacheinfo "120000,$link_object,some/pkg/linked-source"
git -C "$link_repro" commit -q -m 'add linked source' 2>/dev/null
check "symbolic link in release export rejected" 1 \
    run_repro constant "$work/repro-linked" "$link_repro"
expect_in "link refusal names the non-regular object" "non-regular object"

submodule_repro="$work/repro-submodule-checkout"
make_repro_checkout "$submodule_repro"
submodule_commit=$(git -C "$submodule_repro" rev-parse HEAD)
git -C "$submodule_repro" update-index --add \
    --cacheinfo "160000,$submodule_commit,some/pkg/submodule"
git -C "$submodule_repro" commit -q -m 'add submodule' 2>/dev/null
check "submodule in release export rejected" 1 \
    run_repro constant "$work/repro-submodule" "$submodule_repro"
expect_in "submodule refusal names the non-regular object" "non-regular object"

echo "== detect_dirty.swift --release-info =="

if command -v swift >/dev/null 2>&1; then
    # The release-info matrix is behavior-tested against many manifests, so
    # interpreting the planner afresh for every fixture multiplies the suite's
    # compile cost without adding evidence. Compile the exact script once,
    # then exercise that binary in every fixture; a compile failure is itself
    # a regression and the interpreter remains the fallback so the behavioral
    # refusals still run.
    detect_dirty_binary="$work/detect-dirty"
    detect_dirty_runner=(swift "$scripts/detect_dirty.swift")
    if command -v swiftc >/dev/null 2>&1; then
        set +e
        # Compilation is not itself a runtime-dependency fixture: keep the
        # fake readelf/otool pair from reaching any tool the compiler driver
        # may consult, especially in the macOS coverage this harness now has.
        env PATH="$path_before_runtime_fixtures" \
            swiftc "$scripts/detect_dirty.swift" -o "$detect_dirty_binary" \
            >"$work/detect-dirty-compile-out" 2>&1
        compile_status=$?
        set -e
        if [ "$compile_status" -eq 0 ]; then
            detect_dirty_runner=("$detect_dirty_binary")
            passes=$((passes + 1))
            echo "ok   detect_dirty.swift compiles once for release-info fixtures"
        else
            failures=$((failures + 1))
            echo "FAIL detect_dirty.swift compiles once for release-info fixtures"
            sed 's/^/     | /' "$work/detect-dirty-compile-out" | head -5
        fi
    fi

    # A minimal mirror-shaped checkout: meshscale with its release products
    # and one local dependency, so the dependency-closure export path logic
    # runs as well.
    mirror="$work/mirror-checkout"
    mkdir -p "$mirror/infrastructure/meshscale" "$mirror/languages/kmir"
    cat > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt" <<'EOF'
infrastructure
languages/kmir
EOF
    cat > "$mirror/infrastructure/meshscale/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "meshscale",
    products: [
        .executable(name: "meshscaled", targets: ["meshscaled"]),
        .executable(name: "meshscale", targets: ["meshscale"]),
        .executable(name: "meshscale-management", targets: ["mm"]),
        .executable(name: "meshscale-signal", targets: ["ms"]),
        .executable(name: "meshscale-relay", targets: ["mr"]),
    ],
    dependencies: [.package(path: "../../languages/kmir")],
    targets: []
)
EOF
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(
            name: "kmir",
            swiftSettings: [.unsafeFlags(["-enable-builtin-module", "-O"])]),
        .binaryTarget(name: "embedded", path: "Vendor/embedded.xcframework"),
    ]
)
EOF

    output_file="$work/github-output"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$output_file" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ] && [ -f "$output_file" ]; then
        passes=$((passes + 1))
        echo "ok   release-info accepts a registered package"
    else
        failures=$((failures + 1))
        echo "FAIL release-info accepts a registered package"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi

    output_text=$(cat "$output_file" 2>/dev/null || true)
    pin_output() {
        name=$1
        needle=$2
        case "$output_text" in
            *"$needle"*)
                passes=$((passes + 1))
                printf 'ok   %s\n' "$name" ;;
            *)
                failures=$((failures + 1))
                printf 'FAIL %s: outputs missing %s\n' "$name" "$needle" ;;
        esac
    }
    pin_output "macOS matrix carries meshscaled" \
        '"product":"meshscaled"'
    pin_output "Linux matrix fans out to both architectures" \
        '"arch":"aarch64"'
    pin_output "artifact names carry the platform suffix" \
        'meshscaled-macos-arm64'
    pin_output "dependency closure exported for the build" \
        'languages/kmir'
    pin_output "release package itself in the export paths" \
        'infrastructure/meshscale'

    # A newly declared executable product must be consciously registered as a
    # release artifact or excluded as internal tooling. Otherwise the release
    # registry can drift exactly as the package gains user-facing tools.
    meshscale_manifest="$mirror/infrastructure/meshscale/Package.swift"
    cp "$meshscale_manifest" "$work/meshscale-Package.swift"
    awk '
        { print }
        /meshscale-relay/ {
            print "        .executable(name: \"meshscale-audit\", targets: [\"audit\"]),"
        }
    ' "$meshscale_manifest" > "$work/meshscale-with-unclassified.swift"
    mv "$work/meshscale-with-unclassified.swift" "$meshscale_manifest"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-unclassified" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    mv "$work/meshscale-Package.swift" "$meshscale_manifest"
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   unclassified executable product refused"
    else
        failures=$((failures + 1))
        echo "FAIL unclassified executable product refused (status $status)"
    fi
    expect_in "unclassified product refusal names the tool" \
        "meshscale-audit"
    expect_in "unclassified product refusal explains the missing decision" \
        "no release classification"

    # The client release must plan from its independent public package
    # and publish only Linux binaries.
    mkdir -p "$mirror/infrastructure/cairn-external"
    cat > "$mirror/infrastructure/cairn-external/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "cairn",
    products: [
        .executable(name: "cairnd", targets: ["cairnd"]),
        .executable(name: "cairn", targets: ["cairn"]),
        .executable(name: "cairn-bench", targets: ["bench"]),
    ],
    targets: []
)
EOF
    output_file="$work/github-output-cairn"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$output_file" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/cairn-external \
        --tag cairn-26.11.4 --linux-only) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   public Cairn client release accepted"
    else
        failures=$((failures + 1))
        echo "FAIL public Cairn client release accepted (status $status)"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
    check "Cairn's GitHub release has no macOS build" 0 \
        grep -Fxq 'macos=[]' "$output_file"
    check "Cairn's GitHub release includes its Linux daemon" 0 \
        grep -Fq 'cairnd-linux-x86_64' "$output_file"

    github_plan="$work/github-output-meshscale-linux"
    check "GitHub plans a project with local macOS products on Linux alone" 0 \
        bash -c 'cd "$1"; shift; exec "$@"' _ "$mirror" env GITHUB_OUTPUT="$github_plan" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4 --linux-only
    check "GitHub planning excludes the locally built MeshScale macOS artifacts" 0 \
        grep -Fxq 'macos=[]' "$github_plan"

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out2" \
        "${detect_dirty_runner[@]}" --release-info apps/kcode \
        --tag kcode-1.0.0) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   unmirrored package refused"
    else
        failures=$((failures + 1))
        echo "FAIL unmirrored package refused (status $status)"
    fi
    # apps/kcode is registered in releaseProducts but absent from this
    # checkout: the plan must refuse before any builder starts.
    expect_in "refusal explains the missing package" "kcode"

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out3" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag not-a-version) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   malformed tag refused"
    else
        failures=$((failures + 1))
        echo "FAIL malformed tag refused (status $status)"
    fi
    expect_in "malformed tag refusal explains the shape" "major"

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-wrong-tag" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag cairn-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   another package's well-formed tag refused"
    else
        failures=$((failures + 1))
        echo "FAIL another package's well-formed tag refused (status $status)"
    fi
    expect_in "wrong-package refusal names the required prefix" \
        "meshscale-<major>.<minor>[.patch]"

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-prerelease-tag" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4-rc.1) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   matching prerelease tag accepted"
    else
        failures=$((failures + 1))
        echo "FAIL matching prerelease tag accepted (status $status)"
    fi

    # Remove the mirror allow list coverage and the same package must fail.
    printf 'languages/kmir\n' > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out4" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   package outside the mirror allow list refused"
    else
        failures=$((failures + 1))
        echo "FAIL package outside the mirror allow list refused (status $status)"
    fi
    expect_in "mirror refusal names the mirror" "mirror"

    # A private checkout can resolve a path dependency the public mirror
    # would omit. That must still refuse release planning, because the
    # binary would carry code the mirror boundary deliberately withholds.
    # Make it transitive so the check proves it covers the whole dependency
    # closure rather than only the release package's direct edges.
    printf 'infrastructure\nlanguages/kmir\n' > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt"
    mkdir -p "$mirror/swift-packages/privatecrypto"
    cat > "$mirror/swift-packages/privatecrypto/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "privatecrypto", targets: [])
EOF
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [.package(path: "../../swift-packages/privatecrypto")],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out5" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   unmirrored transitive dependency refused"
    else
        failures=$((failures + 1))
        echo "FAIL unmirrored transitive dependency refused (status $status)"
    fi
    expect_in "dependency refusal names the mirror boundary" \
        "not published to the GitHub mirror"

    # A remote dependency is outside the tagged commit even when pinned: the
    # release export cannot carry or mirror-check those bytes, so the build
    # would depend on external state at publication time. Traverse into the
    # dependency and refuse it during planning rather than after a builder
    # has started.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [
        .package(url: "https://example.invalid/private.git", exact: "1.0.0"),
    ],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-remote-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   remote transitive dependency refused"
    else
        failures=$((failures + 1))
        echo "FAIL remote transitive dependency refused (status $status)"
    fi
    expect_in "remote dependency refusal names the tagged export" \
        "outside the exported tagged commit"
    expect_in "remote dependency refusal names the dependency" \
        "https://example.invalid/private.git"

    # Comments are lexical trivia to SwiftPM but were once visible to the
    # scanner's parenthesis count. An opening parenthesis in one must not be
    # able to consume the dependency call's real end and hide the remote input
    # from the export boundary.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [
        .package /* ( */ (
            // path: "../../languages/kmir"
            url: "https://example.invalid/private.git",
            exact: "1.0.0"
        ),
    ],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-comment-hidden-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   comment-hidden remote dependency refused"
    else
        failures=$((failures + 1))
        echo "FAIL comment-hidden remote dependency refused (status $status)"
    fi
    expect_in "comment-hidden dependency refusal names the dependency" \
        "https://example.invalid/private.git"

    # Multiline string contents are string data, not manifest structure. A
    # parenthesis there must not corrupt the scanner's depth either; otherwise
    # a valid-looking string can hide exactly the same remote input.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [
        .package(
            url: """
https://example.invalid/private(
path: "../../languages/kmir"
.git
"""
            , exact: "1.0.0"
        ),
    ],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-string-hidden-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   string-hidden remote dependency refused"
    else
        failures=$((failures + 1))
        echo "FAIL string-hidden remote dependency refused (status $status)"
    fi
    expect_in "string-hidden dependency refusal names the export boundary" \
        "outside the exported tagged commit"

    # A computed local path is also unexportable evidence: SwiftPM would
    # resolve it when running the manifest, but the static plan cannot export
    # it or prove it stays inside the mirror boundary.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [.package(path: "\(checkoutRoot)/swift-packages/privatecrypto")],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-dynamic-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   dynamic transitive dependency path refused"
    else
        failures=$((failures + 1))
        echo "FAIL dynamic transitive dependency path refused (status $status)"
    fi
    expect_in "dynamic dependency refusal names the dynamic path" \
        "dynamic local dependency path"

    # Escaped string construction is dynamic too: Unicode escapes must not
    # spell a parent traversal the static scan fails to recognise.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [.package(path: "\u{2e}\u{2e}/swift-packages/privatecrypto")],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-escaped-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   escaped transitive dependency path refused"
    else
        failures=$((failures + 1))
        echo "FAIL escaped transitive dependency path refused (status $status)"
    fi
    expect_in "escaped dependency refusal names the escaped path" \
        'dynamic local dependency path \u{2e}\u{2e}/swift-packages/privatecrypto'

    # Concatenation is computed even when its first piece is a literal that
    # resolves to a mirrored package. The planner must not mistake that piece
    # for the whole dependency and miss the private tree the evaluated path
    # can reach.
    mkdir -p "$mirror/swift-packages/kten"
    cat > "$mirror/swift-packages/kten/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "kten", targets: [])
EOF
    printf 'infrastructure\nlanguages/kmir\nswift-packages/kten\n' \
        > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt"
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [.package(path: "../../swift-packages/kten" + "/../privatecrypto")],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-concatenated-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   concatenated transitive dependency path refused"
    else
        failures=$((failures + 1))
        echo "FAIL concatenated transitive dependency path refused (status $status)"
    fi
    expect_in "concatenated dependency refusal names the dynamic path" \
        "dynamic local dependency path"

    # Binary targets and host-provided build inputs are the same provenance
    # boundary as package dependencies: anything the tagged export does not
    # statically carry, or whose meaning depends on the build host, must fail
    # planning before a builder starts.
    refuse_kmir_input() {
        name=$1
        needle=$2
        set +e
        (cd "$mirror" && GITHUB_OUTPUT="$work/out-provenance-input" \
            "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
            --tag meshscale-26.11.4) >"$work/last-out" 2>&1
        status=$?
        set -e
        if [ "$status" -eq 1 ]; then
            passes=$((passes + 1))
            echo "ok   $name"
        else
            failures=$((failures + 1))
            echo "FAIL $name (status $status)"
        fi
        expect_in "$name names its build input" "$needle"
    }

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .binaryTarget(
            name: "blob",
            url: "https://example.invalid/blob.xcframework.zip",
            checksum: "00"),
    ]
)
EOF
    refuse_kmir_input "remote binary target refused" \
        "remote binary target https://example.invalid/blob.xcframework.zip"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .binaryTarget(
            name: "blob",
            path: "\(fixtureRoot)/blob.xcframework"),
    ]
)
EOF
    refuse_kmir_input "dynamic binary target path refused" \
        "dynamic binary target path"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .binaryTarget(
            name: "blob",
            path: "Vendor/embedded.xcframework" + "/../escape"),
    ]
)
EOF
    refuse_kmir_input "concatenated binary target path refused" \
        "dynamic binary target path"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .binaryTarget(name: "blob", path: "../blob.xcframework"),
    ]
)
EOF
    refuse_kmir_input "package-escaping binary target path refused" \
        "binary target path ../blob.xcframework outside its package"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .binaryTarget(name: "blob", path: "/opt/private/blob.xcframework"),
    ]
)
EOF
    refuse_kmir_input "absolute binary target path refused" \
        "binary target path /opt/private/blob.xcframework outside its package"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .systemLibrary(
            name: "hostcap",
            path: "Sources/hostcap",
            pkgConfig: "hostcap"),
    ]
)
EOF
    refuse_kmir_input "system-library pkg-config input refused" \
        "system-library or pkg-config build input"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(
            name: "kmir",
            cSettings: [.unsafeFlags(["-I/opt/private"])])
    ]
)
EOF
    refuse_kmir_input "unsafe build flags refused" "unsafe build flags"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let injectedFlags = ["-I/opt/private"]
let package = Package(
    name: "kmir",
    targets: [
        .target(
            name: "kmir",
            cSettings: [.unsafeFlags(
                /* "-enable-builtin-module", "-O" */
                injectedFlags)])
    ]
)
EOF
    refuse_kmir_input "computed unsafe flags are not hidden by comment literals" \
        "unsafe build flags"

    # Build-tool and macro targets execute package code while compiling. Their
    # source being exported does not bound the host state that code can read,
    # so either shape must fail release planning before a builder starts when
    # no exact input-file vetting covers it.
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(
            name: "kmir",
            plugins: [.plugin(name: "generate")]),
        .plugin(
            name: "generate",
            capability: .buildTool()),
    ]
)
EOF
    refuse_kmir_input "unvetted build-tool plugin input refused" \
        "unvetted build-time plugin target generate"

    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    targets: [
        .target(name: "kmir"),
        .macro(name: "compileTime"),
    ]
)
EOF
    refuse_kmir_input "macro target input refused" \
        "compiler macro target"

    # Parent traversal that escapes the checkout must remain an escape. If it
    # were collapsed at the root, this dependency would be mistaken for the
    # root-relative `outside` fixture below and mirror/export the wrong tree.
    mkdir -p "$mirror/outside"
    cat > "$mirror/outside/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "outside", targets: [])
EOF
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "kmir",
    dependencies: [.package(path: "../../../../outside")],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-escaping-dependency" \
        "${detect_dirty_runner[@]}" --release-info infrastructure/meshscale \
        --tag meshscale-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   checkout-escaping dependency refused"
    else
        failures=$((failures + 1))
        echo "FAIL checkout-escaping dependency refused (status $status)"
    fi
    expect_in "escaping dependency refusal names the missing checkout path" \
        "../../outside"
    expect_in "escaping dependency refusal names the checkout boundary" \
        "missing from this checkout"

    # Tarwin release validation registrations are part of the plan's
    # contract. Build a checkout-shaped fixture whose test target uses a
    # custom lowercase path, exactly as the real packages do. Packaging
    # validates its whole target, every present and future suite including
    # the publication throughput benchmark, while image validation also
    # names whole targets even though no suite type carries a target's name.
    # tarboot-set instead names the one producer suite that covers its
    # archive-packing contract; the rest of Tarboot tests kernel loading.
    printf 'infrastructure\nlanguages/kmir\ntessera-packages/tarwin\n' \
        > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt"
    mkdir -p "$mirror/tessera-packages/tarwin/packaging/tests/TarwinPackagingTests" \
        "$mirror/tessera-packages/tarwin/tarwin-image/tests/TarwinImageTests" \
        "$mirror/tessera-packages/tarwin/tarwin-image/tests/TarwinImageLinkTests" \
        "$mirror/tessera-packages/tarwin/tarboot/tests/TarbootTests" \
        "$mirror/tessera-packages/tarwin/tarwin-update" \
        "$mirror/tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall"
    printf '# train record\n' > "$mirror/tessera-packages/tarwin/TARWIN-CHANGES.md"
    printf 'let callNumbers = 0\n' \
        > "$mirror/tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift"
    cat > "$mirror/tessera-packages/tarwin/packaging/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TarwinPackaging",
    products: [
        .executable(name: "tarwin-package-check", targets: ["check"]),
        .executable(name: "tarwin-package-pack", targets: ["pack"]),
    ],
    dependencies: [.package(path: "../tarwin-update")],
    targets: [
        .executableTarget(name: "check"),
        .executableTarget(name: "pack"),
        .testTarget(
            name: "TarwinPackagingTests",
            dependencies: [],
            path: "tests/TarwinPackagingTests"),
    ]
)
EOF
    cat > "$mirror/tessera-packages/tarwin/tarwin-update/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TarwinUpdate",
    dependencies: [.package(path: "../tarwin-syscall")],
    targets: [
        .target(
            name: "TarwinUpdate",
            plugins: [
                .plugin(name: "RunningTrain"),
                .plugin(name: "CallTableDigest"),
            ]),
        .plugin(name: "RunningTrain", capability: .buildTool()),
        .plugin(name: "CallTableDigest", capability: .buildTool()),
    ]
)
EOF
    cat > "$mirror/tessera-packages/tarwin/tarwin-syscall/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "TarwinSyscall", targets: [])
EOF
    cat > "$mirror/tessera-packages/tarwin/packaging/tests/TarwinPackagingTests/ReleaseSuites.swift" <<'EOF'
final class MirrorValidationTests {}
final class PackageValidationTests {}
final class PublicationValidationTests {}
final class RecoveryMediaTests {}
final class TrainPackageArchiveTests {}
final class TrainReleaseMetadataTests {}
EOF
    cat > "$mirror/tessera-packages/tarwin/tarwin-image/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TarwinImage",
    products: [
        .executable(name: "tarwin-image-link", targets: ["link"]),
        .executable(name: "tarwin-image-sign", targets: ["sign"]),
        .executable(name: "tarwin-image-bootsign", targets: ["bootsign"]),
        .executable(name: "tarwin-image-compose", targets: ["compose"]),
        .executable(name: "tarwin-image-stage", targets: ["stage"]),
        .executable(name: "tarwin-image-verify", targets: ["verify"]),
    ],
    targets: [
        .executableTarget(name: "link"),
        .executableTarget(name: "sign"),
        .executableTarget(name: "bootsign"),
        .executableTarget(name: "compose"),
        .executableTarget(name: "stage"),
        .executableTarget(name: "verify"),
        .testTarget(
            name: "TarwinImageTests",
            dependencies: [],
            path: "tests/TarwinImageTests"),
        .testTarget(
            name: "TarwinImageLinkTests",
            dependencies: [],
            path: "tests/TarwinImageLinkTests"),
    ]
)
EOF
    cat > "$mirror/tessera-packages/tarwin/tarwin-image/tests/TarwinImageTests/ImageSuites.swift" <<'EOF'
struct KernelCodeModelTests {}
EOF
    cat > "$mirror/tessera-packages/tarwin/tarwin-image/tests/TarwinImageLinkTests/LinkSuites.swift" <<'EOF'
struct KernelImageLinkTests {}
EOF
    cat > "$mirror/tessera-packages/tarwin/tarboot/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Tarboot",
    products: [
        .executable(name: "tarboot-set", targets: ["set"]),
    ],
    targets: [
        .executableTarget(name: "set"),
        .testTarget(
            name: "TarbootTests",
            dependencies: [],
            path: "tests/TarbootTests"),
    ]
)
EOF
    cat > "$mirror/tessera-packages/tarwin/tarboot/tests/TarbootTests/BootSetArchiveTests.swift" <<'EOF'
struct BootSetArchiveTests {}
EOF

    output_file="$work/github-output-packaging"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$output_file" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/packaging \
        --tag packaging-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   packaging release validation filters resolve"
    else
        failures=$((failures + 1))
        echo "FAIL packaging release validation filters resolve (status $status)"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
    check "packaging validation emits its complete test target" 0 \
        grep -Fq 'TarwinPackagingTests' "$output_file"
    check "vetted train-record plugin input joins the release export" 0 \
        grep -Fq 'tessera-packages/tarwin/TARWIN-CHANGES.md' "$output_file"
    check "vetted call-table plugin input joins the release export" 0 \
        grep -Fq 'tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift' \
        "$output_file"

    # The input registry is part of the release contract, not documentation:
    # if the train record moves, planning must fail before a builder starts
    # rather than letting the plugin rediscover the hole inside one matrix leg.
    mv "$mirror/tessera-packages/tarwin/TARWIN-CHANGES.md" \
        "$work/TARWIN-CHANGES.md"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-missing-plugin-input" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/packaging \
        --tag packaging-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    mv "$work/TARWIN-CHANGES.md" \
        "$mirror/tessera-packages/tarwin/TARWIN-CHANGES.md"
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   missing vetted plugin input refused during planning"
    else
        failures=$((failures + 1))
        echo "FAIL missing vetted plugin input refused during planning (status $status)"
    fi
    expect_in "missing plugin input names the train record" \
        "tessera-packages/tarwin/TARWIN-CHANGES.md"
    expect_in "missing plugin input explains the planning failure" \
        "vetted build-plugin inputs missing"
    if grep -Eq 'MirrorValidationTests|PublicationValidationTests' \
            "$output_file"; then
        failures=$((failures + 1))
        echo "FAIL packaging validation does not enumerate a forgettable suite list"
    else
        passes=$((passes + 1))
        echo "ok   packaging validation does not enumerate a forgettable suite list"
    fi

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-image" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/tarwin-image \
        --tag tarwin-image-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   image validation may name whole test targets"
    else
        failures=$((failures + 1))
        echo "FAIL image validation may name whole test targets (status $status)"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
    check "image matrix carries boot-set signing" 0 \
        grep -Fq '"product":"tarwin-image-bootsign"' "$work/out-image"
    check "image matrix carries boot-set composition" 0 \
        grep -Fq '"product":"tarwin-image-compose"' "$work/out-image"
    check "image matrix carries artifact verification" 0 \
        grep -Fq '"product":"tarwin-image-verify"' "$work/out-image"

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-tarboot" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/tarboot \
        --tag tarboot-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   tarboot release validation suite resolves"
    else
        failures=$((failures + 1))
        echo "FAIL tarboot release validation suite resolves (status $status)"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
    check "tarboot matrix carries the archive packer" 0 \
        grep -Fq '"product":"tarboot-set"' "$work/out-tarboot"
    check "tarboot artifact names carry both Linux architectures" 0 \
        grep -Fq 'tarboot-set-linux-aarch64' "$work/out-tarboot"
    check "tarboot validation emits the archive producer suite" 0 \
        grep -Fq 'BootSetArchiveTests' "$work/out-tarboot"

    # Rename the registered packaging test target away. The plan must refuse
    # before validation jobs start rather than rediscover the phantom filter
    # there.
    manifest="$mirror/tessera-packages/tarwin/packaging/Package.swift"
    cp "$manifest" "$work/packaging-Package.original"
    sed 's/name: "TarwinPackagingTests"/name: "RenamedPackagingTests"/' \
        "$manifest" > "$work/Package.swift"
    mv "$work/Package.swift" "$manifest"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-missing-validation" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/packaging \
        --tag packaging-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   missing validation target refused during planning"
    else
        failures=$((failures + 1))
        echo "FAIL missing validation target refused during planning (status $status)"
    fi
    expect_in "missing validation names the phantom filter" \
        "TarwinPackagingTests"
    expect_in "missing validation explains the resolution failure" \
        "name no test target or suite type"

    # A label inside a comment is trivia to SwiftPM. It must not satisfy the
    # validation registry when the real target has been renamed; otherwise a
    # phantom filter would survive planning and be discovered only after the
    # release jobs had started.
    awk '
        /name: "RenamedPackagingTests"/ {
            print "            // name: \"TarwinPackagingTests\""
        }
        { print }
    ' "$manifest" > "$work/Package.swift"
    mv "$work/Package.swift" "$manifest"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-comment-validation" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/packaging \
        --tag packaging-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   commented-out validation target name refused"
    else
        failures=$((failures + 1))
        echo "FAIL commented-out validation target name refused (status $status)"
    fi
    expect_in "commented target refusal names the phantom filter" \
        "TarwinPackagingTests"

    # A computed custom test path is equally outside the static plan. The
    # planner may not evaluate Swift concatenation and then pretend it knows
    # which suite sources the filter resolution inspected.
    cp "$work/packaging-Package.original" "$manifest"
    sed 's|path: "tests/TarwinPackagingTests"|path: "tests/" + "TarwinPackagingTests"|' \
        "$manifest" > "$work/Package.swift"
    mv "$work/Package.swift" "$manifest"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-dynamic-validation-path" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/packaging \
        --tag packaging-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   dynamic validation target path refused"
    else
        failures=$((failures + 1))
        echo "FAIL dynamic validation target path refused (status $status)"
    fi
    expect_in "dynamic path refusal explains the static boundary" \
        "not statically scannable"
    expect_in "dynamic path refusal names the target" \
        "TarwinPackagingTests"

    # Suite-type evidence is lexical source structure too. A commented-out or
    # string-spelled declaration cannot make tarboot's archive-producer filter
    # real when no suite type is declared in test source.
    cp "$work/packaging-Package.original" "$manifest"
    bootset_suite="$mirror/tessera-packages/tarwin/tarboot/tests/TarbootTests/BootSetArchiveTests.swift"
    cp "$bootset_suite" "$work/BootSetArchiveTests.swift"
    cat > "$bootset_suite" <<'EOF'
// struct BootSetArchiveTests {}
/*
struct BootSetArchiveTests {}
*/
let spelledSuite = "struct BootSetArchiveTests {}"
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-commented-suite" \
        "${detect_dirty_runner[@]}" \
        --release-info tessera-packages/tarwin/tarboot \
        --tag tarboot-26.11.4) >"$work/last-out" 2>&1
    status=$?
    set -e
    mv "$work/BootSetArchiveTests.swift" "$bootset_suite"
    if [ "$status" -eq 1 ]; then
        passes=$((passes + 1))
        echo "ok   comment- or string-spelled validation suite refused"
    else
        failures=$((failures + 1))
        echo "FAIL comment- or string-spelled validation suite refused (status $status)"
    fi
    expect_in "commented suite refusal names the phantom suite" \
        "BootSetArchiveTests"

    # The smoke mode is what push validation applies to the real mirror: it
    # must plan every source-containable Linux registration, not merely the
    # one package a fixture happened to exercise above. Restore the packaging
    # target renamed for the missing-validation refusal and restore kmir after
    # the escape-refusal fixture, then give MeshScale the same kind of remote
    # dependency its real manifest carries; the rest of the checkout-shaped
    # fixture already carries every registered Linux release package and its
    # validation inputs.
    cp "$work/packaging-Package.original" "$manifest"
    cat > "$mirror/languages/kmir/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "kmir", targets: [])
EOF
    cat > "$mirror/infrastructure/meshscale/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "meshscale",
    products: [
        .executable(name: "meshscaled", targets: ["meshscaled"]),
        .executable(name: "meshscale", targets: ["meshscale"]),
        .executable(name: "meshscale-management", targets: ["mm"]),
        .executable(name: "meshscale-signal", targets: ["ms"]),
        .executable(name: "meshscale-relay", targets: ["mr"]),
    ],
    dependencies: [
        .package(path: "../../languages/kmir"),
        .package(url: "https://example.invalid/swift-nio.git", from: "1.0.0"),
    ],
    targets: []
)
EOF
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out-release-smoke" \
        "${detect_dirty_runner[@]}" --release-smoke) >"$work/last-out" 2>&1
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
        passes=$((passes + 1))
        echo "ok   release smoke plans every source-containable registered Linux release"
    else
        failures=$((failures + 1))
        echo "FAIL release smoke plans every source-containable registered Linux release (status $status)"
        sed 's/^/     | /' "$work/last-out" | head -5
    fi
    expect_in "release smoke reports the validated plans" "release-smoke="
    expect_in "release smoke includes packaging" \
        "release-plan-ok=tessera-packages/tarwin/packaging"
    expect_in "release smoke includes the Cairn client" \
        "release-plan-ok=infrastructure/cairn-external"
    expect_in "release smoke marks MeshScale's remote-dependency deferral" \
        "release-plan-deferred=infrastructure/meshscale"
else
    echo "skipped detect_dirty.swift tests: no swift toolchain on PATH"
fi

echo "== publish_release.sh / reconcile_release_assets.sh / verify_release_assets.sh =="

# A fake gh release backend exercises the publication scripts end to end:
# state is one directory per tag holding the asset files, so fixtures can
# seed, inspect and corrupt the backend directly. Failure injection uses
# GH_STUB_FAIL, a comma-separated list of failures: tag-create,
# tag-create-applied, upload, upload-applied, create-applied, delete,
# delete-applied, download-partial and compare fail once, with the
# *-applied variants applying the mutation and then dropping the response —
# the failure mode idempotent retry exists for. asset-list instead fails
# persistently, because the unlistable-release fixture must exhaust the
# reconciliation read retry rather than succeeding on the second read. The
# ref-read, state-read and body-read keys fail one read of the tag ref, the
# release state or the release notes — the transient shape the read-only
# retry in validate_release_state.sh exists for — while their *-always
# variants fail every attempt so the exhaustion verdict is exercised too.
export RELEASE_RETRY_BACKOFF=0
export RELEASE_RUN_ID=424242
export RELEASE_TAG_STATE=absent
pub_marker="<!-- tarwin-release-automation-run:$RELEASE_RUN_ID -->"

ghbin="$work/gh-bin"
mkdir -p "$ghbin"
cat > "$ghbin/gh" <<'GHSTUB'
#!/bin/bash
set -euo pipefail
state=$GH_STUB_STATE

fired() {
    key=$1
    case ",${GH_STUB_FAIL:-}," in
        *",$key,"*) ;;
        *) return 1 ;;
    esac
    marker="$state/.fired-$key"
    if [ -e "$marker" ]; then
        return 1
    fi
    touch "$marker"
    return 0
}

if [ "${1:-}" = api ]; then
    endpoint=${2:-}
    case "$endpoint" in
        'repos/{owner}/{repo}/releases/generate-notes')
            printf 'generated release notes for fixture\n'
            exit 0
            ;;
        'repos/{owner}/{repo}/git/refs')
            ref=
            sha=
            shift 2
            while [ "$#" -gt 0 ]; do
                case $1 in
                    -f)
                        case $2 in
                            ref=refs/tags/*) ref=${2#ref=refs/tags/} ;;
                            sha=*) sha=${2#sha=} ;;
                        esac
                        shift 2
                        ;;
                    *) shift ;;
                esac
            done
            [ -n "$ref" ] && [ -n "$sha" ] || exit 2
            if fired tag-create; then
                exit 1
            fi
            [ ! -e "$state/.refs/$ref" ] || exit 1
            mkdir -p "$state/.refs"
            printf '%s\n' "$sha" > "$state/.refs/$ref"
            if fired tag-create-applied; then
                exit 1
            fi
            exit 0
            ;;
        'repos/{owner}/{repo}/git/ref/tags/'*)
            ref=${endpoint#'repos/{owner}/{repo}/git/ref/tags/'}
            # Read-failure injection exercises the read retry in the state
            # validation scripts: the once-only key must be retried into an
            # acceptance, the persistent key must exhaust the retry into a
            # refusal rather than ever validating unread state.
            if fired ref-read; then
                exit 1
            fi
            case ",${GH_STUB_FAIL:-}," in
                *,ref-read-always,*) exit 1 ;;
            esac
            if [ -f "$state/.refs/$ref" ]; then
                ref_value=$(cat "$state/.refs/$ref")
            elif [ -d "$state/$ref" ]; then
                # Release fixtures seed the release directory directly. Unless
                # a test explicitly seeds or moves the ref, that shorthand
                # represents the ordinary correct tag beside the release.
                ref_value=deadbeef
            else
                exit 1
            fi
            case $ref_value in
                tag:*) printf 'tag %s\n' "${ref_value#tag:}" ;;
                *) printf 'commit %s\n' "$ref_value" ;;
            esac
            exit 0
            ;;
        'repos/{owner}/{repo}/git/tags/'*)
            object=${endpoint#'repos/{owner}/{repo}/git/tags/'}
            [ -f "$state/.tag-objects/$object" ] || exit 1
            cat "$state/.tag-objects/$object"
            exit 0
            ;;
        'repos/{owner}/{repo}/compare/'*)
            comparison=${endpoint#'repos/{owner}/{repo}/compare/'}
            base=${comparison%%...*}
            if fired compare; then
                exit 1
            fi
            [ -f "$state/.compare/$base" ] || exit 1
            cat "$state/.compare/$base"
            exit 0
            ;;
        *) exit 2 ;;
    esac
fi
[ "${1:-}" = release ] || exit 2
op=${2:-}
shift 2 || exit 2

asset_args() {
    # Copy the positional (non-flag) file arguments into the release. Flags
    # that take a value consume the following argument so e.g. the notes file
    # is never mistaken for an asset.
    dest=$1; shift
    skip=0
    for a in "$@"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case $a in
            --target|--title|--notes-file|--jq|--repo) skip=1 ;;
            --*) ;;
            *) [ -f "$a" ] && cp "$a" "$dest/" ;;
        esac
    done
}

case $op in
    view)
        tag=$1; shift
        [ -d "$state/$tag" ] || exit 1
        json_fields=
        while [ "$#" -gt 0 ]; do
            case $1 in
                --json) json_fields=$2; shift 2 ;;
                *) shift ;;
            esac
        done
        if [ "$json_fields" = assets ]; then
            # Unlike the once-only applied-mutation failures above, an
            # unlistable release fixture fails both read attempts: the script
            # must report that evidence as unavailable rather than reconcile.
            case ",${GH_STUB_FAIL:-}," in
                *,asset-list,*) exit 1 ;;
            esac
            ls "$state/$tag"
            exit 0
        fi
        if [ "$json_fields" = body ]; then
            if fired body-read; then
                exit 1
            fi
            case ",${GH_STUB_FAIL:-}," in
                *,body-read-always,*) exit 1 ;;
            esac
            cat "$state/$tag/.body" 2>/dev/null || true
            exit 0
        fi
        if fired state-read; then
            exit 1
        fi
        case ",${GH_STUB_FAIL:-}," in
            *,state-read-always,*) exit 1 ;;
        esac
        draft=false
        prerelease=false
        [ -e "$state/$tag/.draft" ] && draft=true
        [ -e "$state/$tag/.prerelease" ] && prerelease=true
        target=$(cat "$state/$tag/.target" 2>/dev/null \
            || printf '%s' "${GH_STUB_TARGET:-deadbeef}")
        printf '%s %s %s\n' "$draft" "$prerelease" "$target"
        ;;
    create)
        tag=$1; shift
        # GitHub's create is the atomic same-release race point: only one
        # invocation can create the release for a tag. When a tag ref already
        # exists GitHub ignores the requested target and uses the ref instead,
        # the race the publication script must close before uploading assets.
        [ ! -d "$state/$tag" ] || exit 1
        mkdir -p "$state/$tag"
        create_args=("$@")
        requested_target=
        while [ "$#" -gt 0 ]; do
            case $1 in
                --target)
                    requested_target=$2
                    shift 2
                    ;;
                --prerelease)
                    touch "$state/$tag/.prerelease"
                    shift
                    ;;
                --notes-file)
                    cp "$2" "$state/$tag/.body"
                    shift 2
                    ;;
                *) shift ;;
            esac
        done
        release_target=$requested_target
        if [ -f "$state/.refs/$tag" ]; then
            ref_value=$(cat "$state/.refs/$tag")
            case $ref_value in
                tag:*) release_target=$(cat "$state/.tag-objects/${ref_value#tag:}") ;;
                *) release_target=$ref_value ;;
            esac
        fi
        # A fixture can move the tag inside the narrow window after ref
        # creation and before release creation. The create must not carry
        # assets when that happens; the publication script has to detect the
        # wrong target before its separate upload.
        release_target=${GH_STUB_CREATE_TARGET:-$release_target}
        printf '%s\n' "$release_target" > "$state/$tag/.target"
        if [ -n "${GH_STUB_MOVE_REF_AFTER_CREATE:-}" ]; then
            printf '%s\n' "$GH_STUB_MOVE_REF_AFTER_CREATE" > "$state/.refs/$tag"
        fi
        asset_args "$state/$tag" "${create_args[@]}"
        if fired create-applied; then
            exit 1
        fi
        ;;
    upload)
        tag=$1; shift
        [ -d "$state/$tag" ] || exit 1
        if fired upload; then
            exit 1
        fi
        if fired upload-applied; then
            asset_args "$state/$tag" "$@"
            exit 1
        fi
        asset_args "$state/$tag" "$@"
        ;;
    delete-asset)
        tag=$1
        asset=$2
        if fired delete; then
            exit 1
        fi
        if fired delete-applied; then
            rm -f "$state/$tag/$asset"
            exit 1
        fi
        rm -f "$state/$tag/$asset"
        ;;
    download)
        tag=$1; shift
        [ -d "$state/$tag" ] || exit 1
        dir=.
        while [ "$#" -gt 0 ]; do
            case $1 in
                --dir) dir=$2; shift 2 ;;
                *) shift ;;
            esac
        done
        if fired download-partial; then
            # A truncated first asset is the dangerous partial: a retry that
            # does not discard it preserves the corruption through any existing
            # file and condemns the whole release.
            first=$(ls "$state/$tag" | head -1)
            [ -n "$first" ] && echo truncated > "$dir/$first"
            exit 1
        fi
        for f in "$state/$tag"/*; do
            [ -e "$f" ] || continue
            name=$(basename "$f")
            [ -e "$dir/$name" ] || cp "$f" "$dir/"
        done
        ;;
    *) exit 2 ;;
esac
GHSTUB
chmod +x "$ghbin/gh"
export PATH="$ghbin:$PATH"

pub_state="$work/gh-state"
pub_dist="$work/pub-dist"
pub_tag=pkg-26.1.0
pre_tag=pkg-26.1.0-rc.1
export GH_STUB_STATE="$pub_state"

new_pub_fixture() {
    # The verify scratch directory is reset too: it is evidence rather than a
    # cache, so a stale correct byte copy from a previous fixture would mask a
    # missing or corrupt published asset if the script reused it.
    rm -rf "$pub_state" "$pub_dist" "$work/verify"
    mkdir -p "$pub_state" "$pub_dist"
    echo "linux-binary-bytes" > "$pub_dist/tool-linux-arm64"
    echo "macos-binary-bytes" > "$pub_dist/tool-macos-arm64"
    printf 'stored notes\n' > "$work/pub-notes.md"
    GH_STUB_FAIL=
}

seed_pub_release() {
    # Post-publication fixtures begin from a valid automation-owned release.
    # Individual publication-race fixtures above deliberately seed malformed
    # or missing marker state instead of using this helper.
    mkdir -p "$pub_state/$pub_tag"
    printf '%s\n' "$pub_marker" > "$pub_state/$pub_tag/.body"
}

new_pub_fixture
check "fresh create publishes" 0 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef "$work/pub-notes.md"
check "create embeds this run's automation marker" 0 \
    grep -Fqx -- "$pub_marker" "$pub_state/$pub_tag/.body"
check "create landed the linux asset" 0 \
    cmp "$pub_state/$pub_tag/tool-linux-arm64" "$pub_dist/tool-linux-arm64"
check "create landed the macos asset" 0 \
    cmp "$pub_state/$pub_tag/tool-macos-arm64" "$pub_dist/tool-macos-arm64"
check "publication created the tag at the target commit" 0 \
    grep -Fxq deadbeef "$pub_state/.refs/$pub_tag"

new_pub_fixture
mkdir -p "$pub_state/.refs"
echo cafebabe > "$pub_state/.refs/$pub_tag"
check "conflicting existing tag refused before release creation" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "conflicting tag refusal names the foreign commit" "exists at cafebabe"
check "conflicting tag did not create a release" 1 \
    test -d "$pub_state/$pub_tag"

new_pub_fixture
mkdir -p "$pub_state/.refs"
echo deadbeef > "$pub_state/.refs/$pub_tag"
check "correct lightweight tag already present publishes" 0 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef

new_pub_fixture
mkdir -p "$pub_state/.refs" "$pub_state/.tag-objects"
echo tag:annotated-object > "$pub_state/.refs/$pub_tag"
echo deadbeef > "$pub_state/.tag-objects/annotated-object"
check "correct annotated tag already present publishes" 0 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef

new_pub_fixture
check "dropped applied tag creation response resumes" 0 \
    env GH_STUB_FAIL=tag-create-applied bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef
check "resumed tag creation still lands assets" 0 \
    cmp "$pub_state/$pub_tag/tool-linux-arm64" "$pub_dist/tool-linux-arm64"

new_pub_fixture
check "wrong-target release creation rejected before upload" 1 \
    env GH_STUB_CREATE_TARGET=cafebabe bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef
expect_in "wrong-target create refusal names the foreign target" "targets cafebabe"
check "wrong-target creation carried no assets" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
check "tag moved after creation rejected before upload" 1 \
    env GH_STUB_MOVE_REF_AFTER_CREATE=cafebabe bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef
expect_in "moved tag refusal names the foreign commit" "exists at cafebabe"
check "moved tag carried no assets" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
check "create without notes uses generated notes" 0 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
check "generated notes carry the fixture body" 0 \
    grep -Fqx -- "generated release notes for fixture" "$pub_state/$pub_tag/.body"
check "generated notes carry this run's automation marker" 0 \
    grep -Fqx -- "$pub_marker" "$pub_state/$pub_tag/.body"

new_pub_fixture
check "empty workflow run id rejected" 2 \
    env RELEASE_RUN_ID= bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef

new_pub_fixture
check "missing arguments rejected" 2 \
    bash "$scripts/publish_release.sh" "$pub_tag"

new_pub_fixture
mkdir "$work/empty-dist"
check "empty dist refused" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$work/empty-dist" deadbeef

new_pub_fixture
echo stale > "$pub_state/.keep"
mkdir -p "$pub_state/$pub_tag"
printf '%s\n' "$pub_marker" > "$pub_state/$pub_tag/.body"
echo old-bytes > "$pub_state/$pub_tag/tool-linux-arm64"
check "existing release resumes through clobber upload" 0 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef "$work/pub-notes.md"
check "resume replaced the stale asset" 0 \
    cmp "$pub_state/$pub_tag/tool-linux-arm64" "$pub_dist/tool-linux-arm64"

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
touch "$pub_state/$pub_tag/.draft"
check "draft release refused as foreign state" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "draft refusal says why" "is a draft"
check "draft refusal uploaded nothing" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
echo cafebabe > "$pub_state/$pub_tag/.target"
check "release at another target refused as foreign state" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "target refusal names the foreign target" "targets cafebabe"
check "target refusal uploaded nothing" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
check "semver-suffixed tag creates a prerelease" 0 \
    bash "$scripts/publish_release.sh" "$pre_tag" "$pub_dist" deadbeef
check "created prerelease carries the prerelease flag" 0 \
    test -e "$pub_state/$pre_tag/.prerelease"

new_pub_fixture
mkdir -p "$pub_state/$pre_tag"
touch "$pub_state/$pre_tag/.prerelease"
printf '%s\n' "$pub_marker" > "$pub_state/$pre_tag/.body"
check "matching prerelease resumes" 0 \
    bash "$scripts/publish_release.sh" "$pre_tag" "$pub_dist" deadbeef

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
touch "$pub_state/$pub_tag/.prerelease"
check "final tag refuses an existing prerelease" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "prerelease mismatch is named" "prerelease=true, expected false"

new_pub_fixture
mkdir -p "$pub_state/$pre_tag"
check "prerelease tag refuses an existing final release" 1 \
    bash "$scripts/publish_release.sh" "$pre_tag" "$pub_dist" deadbeef
expect_in "final mismatch is named" "prerelease=false, expected true"

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
check "existing release without an automation marker refused" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "marker refusal says why" "does not carry a resumable automation marker"
check "marker refusal uploaded nothing" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
printf '%s\n' '<!-- tarwin-release-automation-run:999999 -->' \
    > "$pub_state/$pub_tag/.body"
check "same-tag race winner's release refused" 1 \
    bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "race refusal says why" "same-tag race state"
check "race refusal uploaded nothing" 1 \
    test -e "$pub_state/$pub_tag/tool-linux-arm64"

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
printf '%s\n' '<!-- tarwin-release-automation-run:999999 -->' \
    > "$pub_state/$pub_tag/.body"
check "pre-existing automation release resumes across runs" 0 \
    env RELEASE_TAG_STATE=matching bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef
check "cross-run resume replaced the assets" 0 \
    cmp "$pub_state/$pub_tag/tool-linux-arm64" "$pub_dist/tool-linux-arm64"

new_pub_fixture
check "empty plan-time tag state rejected" 2 \
    env RELEASE_TAG_STATE= bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef

new_pub_fixture
mkdir -p "$pub_state/$pub_tag"
printf '%s\n' "$pub_marker" > "$pub_state/$pub_tag/.body"
check "dropped upload response retried" 0 \
    env GH_STUB_FAIL=upload bash "$scripts/publish_release.sh" "$pub_tag" "$pub_dist" deadbeef
check "retried upload landed the assets" 0 \
    cmp "$pub_state/$pub_tag/tool-macos-arm64" "$pub_dist/tool-macos-arm64"

new_pub_fixture
check "upload applied then response dropped resumes" 0 \
    env GH_STUB_FAIL=upload-applied bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef
check "resumed applied upload still carries both assets" 0 \
    bash -c "cmp '$pub_state/$pub_tag/tool-linux-arm64' '$pub_dist/tool-linux-arm64' && cmp '$pub_state/$pub_tag/tool-macos-arm64' '$pub_dist/tool-macos-arm64'"

new_pub_fixture
check "create applied then response dropped resumes" 0 \
    env GH_STUB_FAIL=create-applied bash "$scripts/publish_release.sh" \
        "$pub_tag" "$pub_dist" deadbeef "$work/pub-notes.md"
check "resumed create carries both assets" 0 \
    bash -c "cmp '$pub_state/$pub_tag/tool-linux-arm64' '$pub_dist/tool-linux-arm64' && cmp '$pub_state/$pub_tag/tool-macos-arm64' '$pub_dist/tool-macos-arm64'"

# Reconciliation is a mutation and round-trip download is publication
# evidence. Neither may merely trust that the release publish step validated
# moments earlier: a moved tag, a re-targeted release or a body without the
# automation marker is foreign state and must stop before assets are deleted
# or bytes are accepted.
new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo superseded > "$pub_state/$pub_tag/old-asset"
mkdir -p "$pub_state/.refs"
echo cafebabe > "$pub_state/.refs/$pub_tag"
check "moved tag refuses reconciliation" 1 \
    bash "$scripts/reconcile_release_assets.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "reconciliation moved-tag refusal names the foreign commit" \
    "exists at cafebabe"
check "moved-tag reconciliation deleted nothing" 0 \
    test -e "$pub_state/$pub_tag/old-asset"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo superseded > "$pub_state/$pub_tag/old-asset"
printf 'hand-written release notes\n' > "$pub_state/$pub_tag/.body"
check "foreign release marker refuses reconciliation" 1 \
    bash "$scripts/reconcile_release_assets.sh" "$pub_tag" "$pub_dist" deadbeef
expect_in "reconciliation marker refusal says why" \
    "does not carry a resumable automation marker"
check "foreign-marker reconciliation deleted nothing" 0 \
    test -e "$pub_state/$pub_tag/old-asset"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
mkdir -p "$pub_state/.refs"
echo cafebabe > "$pub_state/.refs/$pub_tag"
check "moved tag refuses round-trip verification" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "verification moved-tag refusal names the foreign commit" \
    "exists at cafebabe"
check "moved-tag verification did not create download evidence" 1 \
    test -e "$work/verify"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo cafebabe > "$pub_state/$pub_tag/.target"
check "re-targeted release refuses round-trip verification" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "verification target refusal names the foreign target" \
    "targets cafebabe"
check "re-targeted verification did not create download evidence" 1 \
    test -e "$work/verify"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo superseded > "$pub_state/$pub_tag/old-asset"
check "stale asset reconciled away" 0 \
    bash "$scripts/reconcile_release_assets.sh" "$pub_tag" "$pub_dist" deadbeef
check "stale asset is gone" 1 \
    test -e "$pub_state/$pub_tag/old-asset"
check "planned asset survives reconciliation" 0 \
    cmp "$pub_state/$pub_tag/tool-linux-arm64" "$pub_dist/tool-linux-arm64"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo superseded > "$pub_state/$pub_tag/old-asset"
check "dropped delete response retried" 0 \
    env GH_STUB_FAIL=delete bash "$scripts/reconcile_release_assets.sh" "$pub_tag" "$pub_dist" deadbeef
check "retried delete removed the asset" 1 \
    test -e "$pub_state/$pub_tag/old-asset"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo superseded > "$pub_state/$pub_tag/old-asset"
check "delete applied despite dropped response is success" 0 \
    env GH_STUB_FAIL=delete-applied bash "$scripts/reconcile_release_assets.sh" "$pub_tag" "$pub_dist" deadbeef

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
check "unlistable release refused" 1 \
    env GH_STUB_FAIL=asset-list bash "$scripts/reconcile_release_assets.sh" \
        "$pub_tag" "$pub_dist" deadbeef
expect_in "unlistable refusal names the cause" "could not list published assets"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
check "round-trip verification passes" 0 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "verification announces byte-identity" "byte-identical"

new_pub_fixture
seed_pub_release
cp "$pub_dist/tool-linux-arm64" "$pub_state/$pub_tag/"
check "missing published asset refused" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "missing refusal names the asset" "missing asset tool-macos-arm64"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo corrupted > "$pub_state/$pub_tag/tool-linux-arm64"
check "differing published asset refused" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "differing refusal names the asset" "differs from the built binary"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
echo unplanned > "$pub_state/$pub_tag/extra-asset"
check "unplanned published asset refused" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "unplanned refusal names the asset" "unplanned asset extra-asset"

new_pub_fixture
seed_pub_release
cp "$pub_dist"/* "$pub_state/$pub_tag/"
check "truncated partial download discarded and retried" 0 \
    env GH_STUB_FAIL=download-partial bash "$scripts/verify_release_assets.sh" \
        "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "partial retry still proves byte-identity" "byte-identical"

# Verification scratch is evidence, not a cache. Seed it with the correct
# bytes before corrupting the served asset: a download that preserves existing
# files would accept that stale copy without ever proving what the release
# serves now unless the script empties scratch before the first download.
new_pub_fixture
seed_pub_release
mkdir -p "$work/verify"
cp "$pub_dist"/* "$pub_state/$pub_tag/"
cp "$pub_dist/tool-linux-arm64" "$work/verify/"
echo corrupted > "$pub_state/$pub_tag/tool-linux-arm64"
check "stale scratch bytes cannot mask published corruption" 1 \
    bash "$scripts/verify_release_assets.sh" "$pub_tag" "$pub_dist" "$work/verify" deadbeef
expect_in "scratch-masked corruption is still named" \
    "differs from the built binary"

new_pub_fixture

echo "== validate_release_state.sh =="

# Publication, reconciliation and round-trip verification all revalidate the
# release through this script before mutating or trusting it, so its own
# verdict matrix is pinned directly here rather than only indirectly through
# whichever caller happened to seed foreign state. Each fixture begins from
# one automation-owned release and breaks exactly one property.
new_validate_fixture() {
    rm -rf "$pub_state"
    mkdir -p "$pub_state/$pub_tag" "$pub_state/.refs"
    echo deadbeef > "$pub_state/.refs/$pub_tag"
    printf '%s\n' "$pub_marker" > "$pub_state/$pub_tag/.body"
    GH_STUB_FAIL=
}

new_validate_fixture
check "automation-owned release state validates" 0 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state acceptance announces the match" "still matches deadbeef"

new_validate_fixture
check "state validation refuses missing arguments" 2 \
    bash "$scripts/validate_release_state.sh" "$pub_tag"

new_validate_fixture
check "state validation refuses a non-hexadecimal target" 2 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" nothex

new_validate_fixture
check "state validation refuses an uppercase target" 2 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" DEADBEEF

new_validate_fixture
check "state validation refuses an empty run id" 2 \
    env RELEASE_RUN_ID= bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
check "state validation refuses a non-numeric run id" 2 \
    env RELEASE_RUN_ID=run-x bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
check "state validation refuses an unknown plan-time tag state" 2 \
    env RELEASE_TAG_STATE=conflicting bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef

new_validate_fixture
check "state validation refuses an empty plan-time tag state" 2 \
    env RELEASE_TAG_STATE= bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
echo cafebabe > "$pub_state/.refs/$pub_tag"
check "moved lightweight tag refused during state validation" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state moved-tag refusal names the foreign commit" "exists at cafebabe"

new_validate_fixture
mkdir -p "$pub_state/.tag-objects"
echo tag:annotated-object > "$pub_state/.refs/$pub_tag"
echo deadbeef > "$pub_state/.tag-objects/annotated-object"
check "annotated tag at the target validates" 0 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
mkdir -p "$pub_state/.tag-objects"
echo tag:annotated-object > "$pub_state/.refs/$pub_tag"
echo cafebabe > "$pub_state/.tag-objects/annotated-object"
check "annotated tag peeled to another commit refused" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "peeled-move refusal names the foreign commit" "exists at cafebabe"

new_validate_fixture
touch "$pub_state/$pub_tag/.draft"
check "draft release refused during state validation" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state draft refusal says why" "is a draft"

new_validate_fixture
echo cafebabe > "$pub_state/$pub_tag/.target"
check "re-targeted release refused during state validation" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state target refusal names the foreign target" "targets cafebabe"

new_validate_fixture
touch "$pub_state/$pub_tag/.prerelease"
check "prerelease shape mismatch refused for a final tag" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state final-tag mismatch is named" "prerelease=true, expected false"

new_validate_fixture
mkdir -p "$pub_state/$pre_tag"
echo deadbeef > "$pub_state/.refs/$pre_tag"
printf '%s\n' "$pub_marker" > "$pub_state/$pre_tag/.body"
touch "$pub_state/$pre_tag/.prerelease"
check "matching prerelease shape validates" 0 \
    bash "$scripts/validate_release_state.sh" "$pre_tag" deadbeef

new_validate_fixture
mkdir -p "$pub_state/$pre_tag"
echo deadbeef > "$pub_state/.refs/$pre_tag"
printf '%s\n' "$pub_marker" > "$pub_state/$pre_tag/.body"
check "missing prerelease flag refused for a prerelease tag" 1 \
    bash "$scripts/validate_release_state.sh" "$pre_tag" deadbeef
expect_in "state prerelease-tag mismatch is named" "prerelease=false, expected true"

new_validate_fixture
printf 'hand-written release notes\n' > "$pub_state/$pub_tag/.body"
check "release without an automation marker refused in validation" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "state marker refusal says why" \
    "does not carry a resumable automation marker"

new_validate_fixture
printf 'notes <!-- tarwin-release-automation-run:%s --> trailing\n' \
    "$RELEASE_RUN_ID" > "$pub_state/$pub_tag/.body"
check "marker embedded in a larger line does not count" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
printf '%s \n' "$pub_marker" > "$pub_state/$pub_tag/.body"
check "marker with trailing whitespace does not count" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
printf '%s\n' '<!-- tarwin-release-automation-run:999999 -->' \
    > "$pub_state/$pub_tag/.body"
check "another run's marker refused when the tag was absent" 1 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef
expect_in "absent-tag race refusal says why" "same-tag race state"

new_validate_fixture
printf '%s\n' '<!-- tarwin-release-automation-run:999999 -->' \
    > "$pub_state/$pub_tag/.body"
check "another run's marker accepted when the tag pre-existed" 0 \
    env RELEASE_TAG_STATE=matching bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef

new_validate_fixture
printf '%s\n%s\n' '<!-- tarwin-release-automation-run:999999 -->' \
    "$pub_marker" > "$pub_state/$pub_tag/.body"
check "this run's marker wins beside an earlier one" 0 \
    bash "$scripts/validate_release_state.sh" "$pub_tag" deadbeef

new_validate_fixture
check "transient tag ref read failure retried into acceptance" 0 \
    env GH_STUB_FAIL=ref-read bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef

new_validate_fixture
check "persistently unreadable tag ref refused" 1 \
    env GH_STUB_FAIL=ref-read-always bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef
expect_in "unreadable-ref refusal says why" "could not verify that tag"

new_validate_fixture
check "transient release state read failure retried" 0 \
    env GH_STUB_FAIL=state-read bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef

new_validate_fixture
check "persistently unreadable release state refused" 1 \
    env GH_STUB_FAIL=state-read-always bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef
expect_in "unreadable-state refusal says why" "could not inspect release"

new_validate_fixture
check "transient release notes read failure retried" 0 \
    env GH_STUB_FAIL=body-read bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef

new_validate_fixture
check "persistently unreadable release notes refused" 1 \
    env GH_STUB_FAIL=body-read-always bash "$scripts/validate_release_state.sh" \
        "$pub_tag" deadbeef
expect_in "unreadable-notes refusal says why" "could not inspect the release notes"

new_pub_fixture

echo "== check_release_commit.sh =="

# The fake backend answers a compare query with the status word seeded under
# .compare/<commit>, so each mainline shape can be exercised without a real
# repository network. deadbeef and cafebabe are valid hexadecimal object ids
# for the invocation shape check.
mkdir -p "$pub_state/.compare"
seed_comparison() {
    rm -rf "$pub_state/.compare"
    mkdir -p "$pub_state/.compare"
    printf '%s\n' "$2" > "$pub_state/.compare/$1"
}

seed_comparison deadbeef ahead
check "mainline ancestor accepted" 0 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "ancestor verdict says so" "reachable from the mainline"

seed_comparison deadbeef identical
check "mainline head accepted" 0 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "head verdict says so" "mainline head"

seed_comparison deadbeef behind
check "unmerged commit refused" 1 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "unmerged refusal says so" "unmerged work"

seed_comparison deadbeef diverged
check "diverged commit refused" 1 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "diverged refusal says so" "diverged"

seed_comparison deadbeef ahead
check "transient comparison failure retried" 0 \
    env GH_STUB_FAIL=compare \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "retried comparison still reaches the verdict" \
    "reachable from the mainline"

rm -rf "$pub_state/.compare"
check "unanswerable comparison fails closed" 1 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "unanswerable comparison says so" "could not compare"

seed_comparison deadbeef sideways
check "unexpected comparison status refused" 1 \
    bash "$scripts/check_release_commit.sh" deadbeef
expect_in "unexpected status named" "unexpected status"

check "non-hexadecimal commit rejected as usage error" 2 \
    bash "$scripts/check_release_commit.sh" not-a-commit!!
check "missing commit argument rejected as usage error" 2 \
    bash "$scripts/check_release_commit.sh"

# The verdict must be checked before the build matrix and again before
# publication; the wiring assertions live in the structural section.
rm -rf "$pub_state/.compare"

echo "== release.yml structural checks =="

structural_failed=0
structural_error() {
    echo "FAIL release.yml: $*"
    structural_failed=1
}

release_workflow="$scripts/../workflows/release.yml"
extracted_scripts="$work/release-run-scripts"
mkdir -p "$extracted_scripts"

# Extract every run step using YAML's indentation and block-scalar rules. The
# release container guarantees awk but not Python or a YAML module; validating
# the workflow must therefore not depend on either. This is deliberately a
# narrow extractor for the workflow's own shape rather than a general parser.
awk -v outdir="$extracted_scripts" '
function leading_spaces(line,   n) {
    n = 0
    while (substr(line, n + 1, 1) == " ") n++
    return n
}
inblock {
    ind = leading_spaces($0)
    if ($0 ~ /^[[:space:]]*$/) {
        print "" >> file
        next
    }
    if (ind > runindent) {
        if (!blockindent) blockindent = ind
        print substr($0, blockindent + 1) >> file
        next
    }
    close(file)
    inblock = 0
}
{
    ind = leading_spaces($0)
    if ($0 ~ /^[[:space:]]*run: \|/) {
        n++
        file = outdir "/script-" n ".sh"
        close(file)
        runindent = ind
        blockindent = 0
        inblock = 1
        next
    }
    if ($0 ~ /^[[:space:]]*run: /) {
        n++
        file = outdir "/script-" n ".sh"
        text = $0
        sub(/^[[:space:]]*run:[[:space:]]+/, "", text)
        print text > file
        close(file)
    }
}
END {
    if (inblock) close(file)
    print n > (outdir "/count")
}
' "$release_workflow"

script_count=$(cat "$extracted_scripts/count")
if [ "$script_count" -eq 0 ]; then
    structural_error "no run steps were extracted"
fi
for script in "$extracted_scripts"/script-*.sh; do
    [ -e "$script" ] || continue
    if ! bash -n "$script" 2>"$work/bash-n-error"; then
        structural_error "$(basename "$script") does not parse: $(cat "$work/bash-n-error")"
    fi
    if grep -Fq '${{' "$script"; then
        structural_error "$(basename "$script") interpolates a GitHub expression into shell source"
    fi
done

job_table="$work/release-job-table"
awk '
BEGIN { injobs = 0; job = "" }
/^jobs:/ { injobs = 1; next }
injobs && $0 ~ /^  [A-Za-z0-9_-]+:$/ {
    job = $0
    sub(/^  /, "", job)
    sub(/:$/, "", job)
    jobs[++count] = job
    timeout[job] = 0
    condition[job] = ""
    contents[job] = ""
    continue_error[job] = ""
    failfast[job] = ""
    next
}
injobs && job != "" && $0 ~ /^    timeout-minutes:/ {
    timeout[job] = 1
    next
}
injobs && job != "" && $0 ~ /^    if:/ {
    value = $0
    sub(/^    if:[[:space:]]*/, "", value)
    condition[job] = value
    next
}
injobs && job != "" && $0 ~ /^      contents:/ {
    value = $0
    sub(/^      contents:[[:space:]]*/, "", value)
    contents[job] = value
    next
}
injobs && job != "" && $0 ~ /^    continue-on-error:/ {
    value = $0
    sub(/^    continue-on-error:[[:space:]]*/, "", value)
    continue_error[job] = value
    next
}
injobs && job != "" && $0 ~ /^      fail-fast:/ {
    value = $0
    sub(/^      fail-fast:[[:space:]]*/, "", value)
    failfast[job] = value
    next
}
END {
    for (i = 1; i <= count; i++) {
        job = jobs[i]
        printf "%s\034%d\034%s\034%s\034%s\034%s\n", \
            job, timeout[job], condition[job], contents[job], \
            continue_error[job], failfast[job]
    }
}
' "$release_workflow" > "$job_table"

if [ ! -s "$job_table" ]; then
    structural_error "release.yml declares no jobs"
fi

job_count=0
while IFS=$'\034' read -r job_name has_timeout condition contents continue_error fail_fast; do
    [ -n "$job_name" ] || continue
    job_count=$((job_count + 1))
    if [ "$has_timeout" != 1 ]; then
        structural_error "job $job_name has no timeout-minutes"
    fi
    if [ -n "$continue_error" ]; then
        structural_error "job $job_name carries job-level continue-on-error"
    fi
    case "$job_name" in
        build-linux)
            if [ "$fail_fast" != false ]; then
                structural_error "matrix job $job_name does not disable fail-fast cancellation"
            fi
            ;;
    esac
    case "$job_name" in
        plan|validate-linux|build-linux|release)
            case "$condition" in
                *"github.event_name == 'workflow_dispatch'"*) ;;
                *) structural_error "release job $job_name is not limited to manual dispatch" ;;
            esac
            ;;
        automation-test|release-plan-smoke)
            if [ "$condition" != "github.event_name != 'workflow_dispatch'" ]; then
                structural_error "$job_name does not run only for push/pull validation"
            fi
            ;;
    esac
    if [ "$job_name" = release ]; then
        if [ "$contents" != write ]; then
            structural_error "release publication lacks explicit contents: write"
        fi
    elif [ "$contents" = write ]; then
        structural_error "job $job_name carries unnecessary contents: write"
    fi
done < "$job_table"

for required in automation-test release-plan-smoke plan validate-linux build-linux release; do
    if ! awk -F '\034' -v want="$required" \
            '$1 == want { found = 1 } END { exit !found }' "$job_table"; then
        structural_error "release.yml declares no $required job"
    fi
done

top_contents=$(awk '
    /^permissions:/ { in_permissions = 1; next }
    in_permissions && /^  contents:/ {
        value = $0
        sub(/^  contents:[[:space:]]*/, "", value)
        print value
        exit
    }
' "$release_workflow")
if [ "$top_contents" != read ]; then
    structural_error "workflow default token is not read-only"
fi

# A workflow concurrency group has only one pending slot by default: a newer
# dispatch replaces the older pending one even when cancel-in-progress is
# false. Release publication must never lose an invocation that way; same-tag
# races are already rejected by the pre- and post-build tag checks.
if grep -Eq '^concurrency:' "$release_workflow"; then
    structural_error "release.yml uses a workflow concurrency group that can cancel a pending dispatch"
fi

# Release automation is repository content too: it must not depend on one
# machine's home, root or toolchain installation layout. The test harness is
# excluded because its fixtures deliberately spell forbidden runtime paths as
# attack data; every operative workflow and script is scanned. The pattern
# pieces are concatenated so this harness's own scanner text is not a hit.
machine_path_pattern='/''Users/|/''root/|/''Applications/|swiftly/toolchains|toolchains/[0-9]|(^|[^A-Za-z0-9])home/'
machine_path_hits="$work/machine-path-hits"
: > "$machine_path_hits"
for scanned in "$release_workflow" "$scripts"/*.sh "$scripts"/*.swift; do
    [ -e "$scanned" ] || continue
    if [ "$(basename "$scanned")" = test_release_scripts.sh ]; then
        continue
    fi
    grep -HnE "$machine_path_pattern" "$scanned" >> "$machine_path_hits" || true
done
if [ -s "$machine_path_hits" ]; then
    sed 's/^/     | /' "$machine_path_hits" | head -10
    structural_error "release automation carries a hard-coded machine or toolchain path"
fi
if grep -Eq '^    runs-on: (macos|xcode)' "$release_workflow"; then
    structural_error "GitHub releases schedule a macOS runner"
fi
if [ "$(grep -Fc 'bash .github/scripts/check_linux_toolchain.sh' \
        "$release_workflow")" -ne 5 ]; then
    structural_error "Linux automation, smoke, planning, validation and build legs do not all validate the active Swift 6.4.2 toolchain"
fi
if [ "$(grep -Fc 'bash .github/scripts/install_cairn_fuse_headers.sh' \
        "$release_workflow")" -ne 2 ]; then
    structural_error "Cairn validation and build legs do not both install FUSE headers through the retried script"
fi
if grep -Eq '^[[:space:]]+apt-get([[:space:]]|$)' "$release_workflow"; then
    structural_error "release.yml installs system packages inline without the retried script"
fi
container_refs="$work/release-container-refs"
awk '$1 == "container:" { print $2 }' "$release_workflow" > "$container_refs"
if [ ! -s "$container_refs" ]; then
    structural_error "release.yml declares no Linux container image"
else
    if [ "$(sort -u "$container_refs" | wc -l | tr -d ' ')" -ne 1 ]; then
        structural_error "Linux release jobs do not use one identical container image"
    fi
    while IFS= read -r container_ref; do
        if ! printf '%s\n' "$container_ref" | grep -Eq '^[^[:space:]]+@sha256:[0-9a-f]{64}$'; then
            structural_error "Linux container image '$container_ref' is not pinned to an immutable sha256 digest"
        fi
    done < "$container_refs"
fi

# The actions themselves are part of the release build's supply chain. A
# major-version tag is mutable, so it cannot be the reference that gates or
# transfers reproducible artifacts: require every action use to resolve one
# immutable full-length commit instead. The exact commits may move forward as
# actions are deliberately updated; what may not regress is the immutability
# of the reference. YAML comments after the reference carry the human-readable
# action version and are not part of the machine-checked field.
action_refs="$work/release-action-refs"
awk '$1 == "uses:" { print $2 }' "$release_workflow" > "$action_refs"
if [ ! -s "$action_refs" ]; then
    structural_error "release.yml declares no action uses"
else
    while IFS= read -r action_ref; do
        [ -n "$action_ref" ] || continue
        if ! printf '%s\n' "$action_ref" | grep -Eq \
                '^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+@[0-9a-f]{40}$'; then
            structural_error "action reference '$action_ref' is not pinned to an immutable full-length commit"
        fi
    done < "$action_refs"
fi
if grep -Eq 'xcode-select[[:space:]]+(-s|--switch)([[:space:]]|$)' "$release_workflow"; then
    structural_error "release.yml discovers a toolchain through a machine-specific installation path"
fi

if [ "$(grep -Fc 'swift .github/scripts/detect_dirty.swift --release-smoke' \
        "$release_workflow")" -ne 1 ]; then
    structural_error "release.yml does not smoke-plan the registered Linux releases"
fi
for required_path in \
    GITHUB_MIRROR_ALLOW_LIST.txt \
    tessera-packages/tarwin/TARWIN-CHANGES.md \
    tessera-packages/tarwin/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift \
    tessera-packages/tarwin/tarwin-image/tests/**/*.swift \
    tessera-packages/tarwin/tarboot/tests/**/*.swift \
    tessera-packages/tarwin/packaging/tests/**/*.swift; do
    if [ "$(grep -Fc -- "- $required_path" "$release_workflow")" -ne 2 ]; then
        structural_error "push/pull release smoke trigger does not cover $required_path"
    fi
done
if [ "$(grep -Fc -- "- '**/Package.swift'" "$release_workflow")" -ne 2 ]; then
    structural_error "push/pull release smoke trigger does not cover package manifests"
fi

regression_counts=$(awk '
    /^jobs:/ { injobs = 1; next }
    injobs && $0 ~ /^  [A-Za-z0-9_-]+:$/ {
        job = $0
        sub(/^  /, "", job)
        sub(/:$/, "", job)
    }
    injobs && $0 == "        run: bash .github/scripts/test_release_scripts.sh" {
        count[job]++
    }
    END {
        printf "%d %d", count["automation-test"], count["plan"]
    }
' "$release_workflow")
if [ "$regression_counts" != "1 1" ]; then
    structural_error "automation-test and plan do not each regression-test the automation"
fi

# The verdict gate and the exact artifact-set validation decide what may be
# published, so they must be the regression-tested scripts rather than shell
# embedded in the workflow, which only the parse check above could cover.
grep -Fq 'bash .github/scripts/gate_release_results.sh' "$release_workflow" || \
    structural_error "release job does not gate through gate_release_results.sh"
grep -Fq 'bash .github/scripts/check_release_artifacts.sh' "$release_workflow" || \
    structural_error "release job does not validate through check_release_artifacts.sh"
if [ "$(grep -Fc 'bash .github/scripts/validate_runtime_dependencies.sh' \
        "$release_workflow")" -ne 1 ]; then
    structural_error "the Linux build leg does not inspect runtime dependencies"
fi
if [ "$(grep -Fc 'RELEASE_RUN_ID: ${{ github.run_id }}' \
        "$release_workflow")" -ne 3 ]; then
    structural_error "publication, reconciliation and verification are not all scoped to the workflow run id"
fi
if [ "$(grep -Fc 'RELEASE_TAG_STATE: ${{ needs.plan.outputs.tag_state }}' \
        "$release_workflow")" -ne 3 ]; then
    structural_error "publication, reconciliation and verification do not all receive the plan-time tag state"
fi
grep -Fq 'tag_state: ${{ steps.tag-state.outputs.state }}' "$release_workflow" || \
    structural_error "plan does not output the pre-build tag state"
grep -Fq 'EMIT_TAG_STATE: "1"' "$release_workflow" || \
    structural_error "plan does not opt into pre-build tag state output"
if [ "$(grep -Fc 'bash .github/scripts/check_release_commit.sh "$GITHUB_SHA"' \
        "$release_workflow")" -ne 2 ]; then
    structural_error "plan and release do not both verify mainline reachability"
fi
for script in "$extracted_scripts"/script-*.sh; do
    [ -e "$script" ] || continue
    if grep -Fq 'require_success' "$script"; then
        structural_error "$(basename "$script") reimplements the verdict gate inline"
    fi
done

grep -Eq '^  workflow_dispatch:' "$release_workflow" || \
    structural_error "release.yml is not manually dispatched"
grep -Eq '^  push:' "$release_workflow" || \
    structural_error "push validation trigger is missing"
grep -Eq '^  pull_request:' "$release_workflow" || \
    structural_error "pull-request validation trigger is missing"
grep -Eq '^    branches: \[main\]$' "$release_workflow" || \
    structural_error "push validation is not limited to main"
if [ "$(grep -Ec '^      - \.github/workflows/release\.yml$' "$release_workflow")" -ne 2 ] || \
       [ "$(grep -Ec '^      - \.github/scripts/\*\*$' "$release_workflow")" -ne 2 ]; then
    structural_error "push/pull validation does not cover the workflow and scripts"
fi

if [ "$structural_failed" -eq 0 ]; then
    passes=$((passes + 1))
    echo "ok   release.yml: $job_count jobs carry timeouts, every embedded script parses"
else
    failures=$((failures + 1))
fi

echo
echo "$passes passed, $failures failed"
[ "$failures" -eq 0 ]
