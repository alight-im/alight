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
# Requires bash, git, python3 with PyYAML and — for the detect_dirty.swift
# section — a swift toolchain on PATH.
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

macho_thin() {
    # macho_thin <output> <cputype-hex>: thin Mach-O magic + cputype + padding.
    python3 - "$1" "$2" <<'EOF'
import sys
header = bytes.fromhex("cffaedfe") + bytes.fromhex(sys.argv[2])
open(sys.argv[1], "wb").write(header + b"\0" * 64)
EOF
}

elf() {
    # elf <output> <type-hex> <machine-hex>: ELF magic, e_type at offset 16,
    # e_machine at offset 18.
    python3 - "$1" "$2" "$3" <<'EOF'
import sys
blob = bytearray(64)
blob[0:4] = bytes.fromhex("7f454c46")
blob[16:18] = bytes.fromhex(sys.argv[2])
blob[18:20] = bytes.fromhex(sys.argv[3])
open(sys.argv[1], "wb").write(bytes(blob))
EOF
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

# Fat Mach-O (big-endian): magic cafebabe, one slice whose cputype is arm64.
python3 - "$binaries/fat-arm64" <<'EOF'
import sys
blob = bytearray(128)
blob[0:4] = bytes.fromhex("cafebabe")
blob[4:8] = (1).to_bytes(4, "big")
blob[8:12] = bytes.fromhex("0100000c")
open(sys.argv[1], "wb").write(bytes(blob))
EOF
check "fat Mach-O with arm64 slice accepted" 0 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-arm64" macos-arm64

python3 - "$binaries/fat-noarm" <<'EOF'
import sys
blob = bytearray(128)
blob[0:4] = bytes.fromhex("cafebabe")
blob[4:8] = (1).to_bytes(4, "big")
blob[8:12] = bytes.fromhex("01000007")
open(sys.argv[1], "wb").write(bytes(blob))
EOF
check "fat Mach-O without arm64 slice refused" 1 \
    bash "$scripts/validate_binary.sh" "$binaries/fat-noarm" macos-arm64
expect_in "fat refusal names the missing slice" "no arm64 slice"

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

check "absent tag accepted" 0 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-1.0.0 '$first_commit'"
expect_in "absent tag says so" "does not exist yet"

git -C "$client" tag pkg-1.0.0 "$first_commit"
git -C "$client" push -q origin refs/tags/pkg-1.0.0 2>/dev/null
check "lightweight tag at this commit accepted" 0 \
    bash -c "cd '$client' && bash '$scripts/check_release_tag.sh' pkg-1.0.0 '$first_commit'"
expect_in "matching tag is resumable" "resumable"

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
✔ Test run with 7 tests passed after 0.003 seconds.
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
✔ Test run with 7 tests passed after 0.003 seconds.
EOF
run_validation testing-skipped "skipped test rejected" 1
expect_in "skip refusal says skipped" "skipped at least one"

cat > "$work/logs/testing-known" <<'EOF'
◇ Test run started.
━ Test broken() known issue
✔ Test run with 7 tests passed after 0.003 seconds.
EOF
run_validation testing-known "known issue rejected" 1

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

echo "== verify_reproducible_build.sh input hardening =="

# The reproducibility proof itself takes two full release builds, so the
# harness covers the refusal paths that decide whether those builds ever
# mean anything: bad invocations, path traversal and a dependency closure
# that omits the release package must all be rejected before any compile.
repro="$work/repro-checkout"
mkdir -p "$repro/some/pkg"
printf '// fixture\n' > "$repro/some/pkg/Package.swift"
git init -q "$repro"
git -C "$repro" config user.email fixture@example.invalid
git -C "$repro" config user.name fixture
git -C "$repro" add some/pkg/Package.swift 2>/dev/null
git -C "$repro" commit -q -m fixture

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
# the fixture mode. A host-detail-sensitive stream must fail the proof, which
# is what keeps the verifier from passing merely because both builds shared
# one runner's HOME, user name, locale and timezone.
reprobin="$work/reprobin"
mkdir -p "$reprobin"
cat > "$reprobin/swift" <<'EOF'
#!/bin/bash
set -euo pipefail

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
case "${FAKE_BINARY_MODE:-constant}" in
    constant)
        printf 'reproducible fixture binary\n'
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
    *)
        exit 2
        ;;
esac > ".build/release/$product"
EOF
chmod +x "$reprobin/swift"

run_repro() {
    mode=$1
    output=$2
    (cd "$repro" && PATH="$reprobin:$PATH" \
        FAKE_BINARY_MODE="$mode" RELEASE_PATHS=some/pkg \
        bash "$scripts/verify_reproducible_build.sh" \
        some/pkg product "$output")
}

check "constant independent builds accepted" 0 \
    run_repro constant "$work/repro-constant"
expect_in "accepted proof says reproducible" "is reproducible"
check "verified binary copied to its output" 0 \
    test -f "$work/repro-constant"

check "embedded home path rejected" 1 \
    run_repro home "$work/repro-home"
expect_in "home refusal names reproducibility" "not reproducible"

check "host-environment embedding rejected" 1 \
    run_repro environment "$work/repro-environment"
expect_in "environment refusal names reproducibility" "not reproducible"

check "checkout-path embedding rejected" 1 \
    run_repro path "$work/repro-path"
expect_in "path refusal names reproducibility" "not reproducible"

echo "== detect_dirty.swift --release-info =="

if command -v swift >/dev/null 2>&1; then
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
let package = Package(name: "kmir", targets: [])
EOF

    output_file="$work/github-output"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$output_file" \
        swift "$scripts/detect_dirty.swift" --release-info infrastructure/meshscale \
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

    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out2" \
        swift "$scripts/detect_dirty.swift" --release-info apps/kcode \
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
        swift "$scripts/detect_dirty.swift" --release-info infrastructure/meshscale \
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

    # Remove the mirror allow list coverage and the same package must fail.
    printf 'languages/kmir\n' > "$mirror/GITHUB_MIRROR_ALLOW_LIST.txt"
    set +e
    (cd "$mirror" && GITHUB_OUTPUT="$work/out4" \
        swift "$scripts/detect_dirty.swift" --release-info infrastructure/meshscale \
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
else
    echo "skipped detect_dirty.swift tests: no swift toolchain on PATH"
fi

echo "== release.yml structural checks =="

set +e
python3 - "$scripts/../workflows/release.yml" <<'EOF'
import subprocess
import sys
import tempfile
import os

try:
    import yaml
except ImportError:
    print("skipped release.yml checks: PyYAML unavailable")
    sys.exit(0)

path = sys.argv[1]
with open(path) as handle:
    workflow = yaml.safe_load(handle)

failures = []

jobs = workflow.get("jobs", {})
if not jobs:
    failures.append("release.yml declares no jobs")
for name, job in jobs.items():
    if "timeout-minutes" not in job:
        failures.append(f"job {name} has no timeout-minutes")
    for step in job.get("steps", []):
        script = step.get("run")
        if script is None:
            continue
        label = f"{name}/{step.get('name', step.get('id', 'run'))}"
        with tempfile.NamedTemporaryFile(
                mode="w", suffix=".sh", delete=False) as temp:
            temp.write(script)
            temp_path = temp.name
        # bash -n parses without executing; -o pipefail and unset variables
        # are workflow runtime behaviour, not syntax.
        result = subprocess.run(["bash", "-n", temp_path],
                                capture_output=True, text=True)
        os.unlink(temp_path)
        if result.returncode != 0:
            failures.append(f"{label}: bash -n fails: {result.stderr.strip()}")
        if "${{ inputs" in script:
            failures.append(
                f"{label}: dispatch inputs interpolated into shell source")

if workflow.get("permissions", {}).get("contents") != "read":
    failures.append("workflow default token is not read-only")
if jobs.get("release", {}).get("permissions", {}).get("contents") != "write":
    failures.append("release publication lacks explicit contents: write")
for name, job in jobs.items():
    if name != "release" and job.get("permissions", {}).get("contents") == "write":
        failures.append(f"job {name} carries unnecessary contents: write")

release_jobs = ["plan", "validate-linux", "validate-macos",
                "build-macos", "build-linux", "release"]
for name in release_jobs:
    condition = jobs.get(name, {}).get("if", "")
    if "github.event_name == 'workflow_dispatch'" not in condition:
        failures.append(f"release job {name} is not limited to manual dispatch")

automation = jobs.get("automation-test", {})
if automation.get("if") != "github.event_name != 'workflow_dispatch'":
    failures.append("automation-test does not run only for push/pull validation")
automation_steps = automation.get("steps", [])
if not any("test_release_scripts.sh" in step.get("run", "")
           for step in automation_steps):
    failures.append("push/pull validation does not regression-test the automation")

plan_steps = jobs.get("plan", {}).get("steps", [])
if not any("test_release_scripts.sh" in step.get("run", "")
           for step in plan_steps):
    failures.append("plan does not regression-test the release automation")

on = workflow.get(True) or workflow.get("on", {})
if "workflow_dispatch" not in on:
    failures.append("release.yml is not manually dispatched")
for event in ["push", "pull_request"]:
    paths = on.get(event, {}).get("paths", [])
    if ".github/workflows/release.yml" not in paths or \
            ".github/scripts/**" not in paths:
        failures.append(f"{event} does not validate release automation changes")
if on.get("push", {}).get("branches") != ["main"]:
    failures.append("push validation is not limited to main")

if failures:
    for failure in failures:
        print(f"FAIL release.yml: {failure}")
    sys.exit(1)
print(f"ok   release.yml: {len(jobs)} jobs carry timeouts, "
      "every embedded script parses and inputs pass through the environment")
EOF
structural_status=$?
set -e
if [ "$structural_status" -eq 0 ]; then
    passes=$((passes + 1))
else
    failures=$((failures + 1))
fi

echo
echo "$passes passed, $failures failed"
[ "$failures" -eq 0 ]
