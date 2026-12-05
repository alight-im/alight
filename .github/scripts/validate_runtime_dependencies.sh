#!/bin/bash
# Validate one staged release binary's dynamic dependencies against the
# release portability contract. A release download is one executable file,
# not the private Swift toolchain installation that built it: Linux artifacts
# must not carry NEEDED entries for the Swift runtime, core libraries or
# test libraries the toolchain provides, and must not carry RPATH or RUNPATH
# entries at all: a single-file release has no library directory to search,
# while a host search path can silently resolve even a system soname to the
# builder's private copy. macOS artifacts may reference only the operating
# system's own `/usr/lib` and `/System/Library` objects.
# Validation is deliberately separate from validate_binary.sh's object-format
# proof: that proof is byte-only and platform-neutral, while dependency
# inspection uses the host platform's readelf or otool on the builder that
# produced the artifact. Linux validation also requires the architecture's
# standard glibc program interpreter when the ELF is dynamically linked: an
# interpreter baked into the build container's layout is as non-portable as
# an RPATH even when every NEEDED entry is a bare system soname, while a
# fully static executable has no interpreter to validate. Linux artifacts are
# inspected again after the artifact round-trip in the Ubuntu release job.
#
# Usage: validate_runtime_dependencies.sh <file> <platform>
#   platform: macos-arm64 | linux-x86_64 | linux-aarch64
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: validate_runtime_dependencies.sh <file> <platform>" >&2
    exit 2
fi
file=$1
platform=$2

[ -f "$file" ] || { echo "$file: missing" >&2; exit 1; }

validate_linux() {
    readelf_tool=
    if command -v readelf >/dev/null 2>&1; then
        readelf_tool=readelf
    elif command -v llvm-readelf >/dev/null 2>&1; then
        readelf_tool=llvm-readelf
    else
        echo "neither readelf nor llvm-readelf is available; cannot inspect Linux runtime dependencies" >&2
        exit 1
    fi

    # Inspection output is redirected rather than captured through a command
    # substitution: with a redirection the inspected tool is a direct child
    # whose exit status is exact, while a substitution interposes a subshell
    # whose own death can masquerade as the tool having failed.
    dynamic=$(mktemp "${TMPDIR:-/tmp}/tarwin-runtime-inspection.XXXXXX")
    program_headers=$(mktemp "${TMPDIR:-/tmp}/tarwin-program-headers.XXXXXX")
    trap 'rm -f "$dynamic" "$program_headers"' EXIT
    if ! LC_ALL=C "$readelf_tool" -d "$file" >"$dynamic" 2>&1; then
        echo "$file: could not inspect ELF dynamic dependencies" >&2
        cat "$dynamic" >&2
        exit 1
    fi
    if ! LC_ALL=C "$readelf_tool" -l "$file" >"$program_headers" 2>&1; then
        echo "$file: could not inspect ELF program headers" >&2
        cat "$program_headers" >&2
        exit 1
    fi

    # The INTERP program-header type and its decoded payload must agree.
    # Counting the type as well as the payload keeps a dynamically linked
    # artifact from being mistaken for a static one when readelf cannot decode
    # or a future tool prints the payload in a shape this validator does not
    # understand. The payload parser uses the line's final bracket rather than
    # a character-class guess: even a punctuation-bearing foreign loader path
    # must be inspected well enough to refuse, never overlooked as static.
    interpreter_header_count=$(awk '
        $1 == "INTERP" { count += 1 }
        END { print count + 0 }
    ' "$program_headers")
    if ! interpreters=$(awk '
        BEGIN { prefix = "[Requesting program interpreter: " }
        {
            start = index($0, prefix)
            if (start == 0) next
            text = substr($0, start + length(prefix))
            if (length(text) < 2 ||
                    substr(text, length(text), 1) != "]") {
                malformed = 1
                next
            }
            value = substr(text, 1, length(text) - 1)
            if (value == "") {
                malformed = 1
            } else {
                print value
            }
        }
        END { exit malformed ? 1 : 0 }
    ' "$program_headers"); then
        echo "$file: could not parse the ELF program interpreter" >&2
        exit 1
    fi
    interpreter_count=$(printf '%s\n' "$interpreters" | sed '/^$/d' | wc -l | tr -d ' ')
    if [ "$interpreter_header_count" -ne "$interpreter_count" ]; then
        echo "$file: ELF program-header and interpreter payload counts disagree" >&2
        exit 1
    fi
    if [ "$interpreter_count" -gt 1 ]; then
        echo "$file: ELF carries more than one program interpreter" >&2
        exit 1
    fi
    if [ "$interpreter_count" -eq 1 ]; then
        interpreter=$interpreters
        case "$platform" in
            linux-x86_64)
                expected_interpreter=/lib64/ld-linux-x86-64.so.2
                ;;
            linux-aarch64)
                expected_interpreter=/lib/ld-linux-aarch64.so.1
                ;;
            *)
                echo "unknown Linux platform '$platform'" >&2
                exit 2
                ;;
        esac
        if [ "$interpreter" != "$expected_interpreter" ]; then
            echo "$file: ELF program interpreter '$interpreter' is not the portable $platform system loader '$expected_interpreter'" >&2
            echo "a release executable must enter through the architecture's standard system loader, not a toolchain or build-container path" >&2
            exit 1
        fi
    fi
    dependencies=$(awk '
        /\(NEEDED\)/ {
            line = $0
            if (match(line, /\[[^]]+\]/)) {
                print substr(line, RSTART + 1, RLENGTH - 2)
            }
        }
    ' "$dynamic")
    if [ -n "$dependencies" ] && [ "$interpreter_count" -eq 0 ]; then
        echo "$file: ELF carries dynamic dependencies but no program interpreter" >&2
        echo "a dynamically linked release executable cannot start without its system loader" >&2
        exit 1
    fi
    search_paths=$(awk '
        /\((RPATH|RUNPATH)\)/ {
            line = $0
            kind = "RUNPATH"
            if (line ~ /\(RPATH\)/) kind = "RPATH"
            if (match(line, /\[[^]]*\]/)) {
                value = substr(line, RSTART + 1, RLENGTH - 2)
            } else {
                value = "unparseable entry"
            }
            print kind ": " value
        }
    ' "$dynamic")

    if [ -n "$search_paths" ]; then
        echo "$file: ELF runtime search paths are non-portable:" >&2
        printf '%s\n' "$search_paths" | sed 's/^/  /' >&2
        echo "a release executable is one file; its dependencies must resolve" \
            "only through the system loader search order" >&2
        exit 1
    fi

    bad_dependencies=
    bad_paths=
    while IFS= read -r dependency; do
        [ -n "$dependency" ] || continue
        lower=$(printf '%s' "$dependency" | tr '[:upper:]' '[:lower:]')
        case "$dependency" in
            */*)
                bad_paths="$bad_paths $dependency"
                ;;
        esac
        case "$lower" in
            *swift*|libfoundation*|lib_foundation*|libdispatch*|libblocksruntime*|libxctest*|libtesting*)
                bad_dependencies="$bad_dependencies $dependency"
                ;;
        esac
    done <<<"$dependencies"

    if [ -n "$bad_paths" ]; then
        echo "$file: ELF runtime dependency is a non-portable path:${bad_paths}" >&2
        echo "a release executable must resolve system libraries by soname, not bake in the build host's layout" >&2
        exit 1
    fi
    if [ -n "$bad_dependencies" ]; then
        echo "$file: Linux release binary depends on Swift toolchain runtime:${bad_dependencies}" >&2
        echo "release artifacts statically link that runtime; a machine without the build toolchain could not start this download" >&2
        exit 1
    fi

    if [ "$interpreter_count" -eq 1 ]; then
        echo "$file: no Swift toolchain or non-portable path runtime dependencies; portable program interpreter $interpreter"
    else
        echo "$file: no Swift toolchain or non-portable path runtime dependencies; no program interpreter"
    fi
}

validate_macos() {
    if ! command -v otool >/dev/null 2>&1; then
        echo "otool is unavailable; cannot inspect macOS runtime dependencies" >&2
        exit 1
    fi

    # Same redirection rather than substitution as the Linux inspection above.
    listing=$(mktemp "${TMPDIR:-/tmp}/tarwin-macho-inspection.XXXXXX")
    trap 'rm -f "$listing"' EXIT
    if ! LC_ALL=C otool -L "$file" >"$listing" 2>&1; then
        echo "$file: could not inspect Mach-O dynamic dependencies" >&2
        cat "$listing" >&2
        exit 1
    fi
    dependencies=$(awk '
        NR > 1 && $0 ~ /^[[:space:]]/ {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+\([^)]*\).*$/, "", line)
            if (line != "") print line
        }
    ' "$listing")

    bad_dependencies=
    while IFS= read -r dependency; do
        [ -n "$dependency" ] || continue
        case "$dependency" in
            /usr/lib/*|/System/Library/*) ;;
            *)
                bad_dependencies="$bad_dependencies $dependency"
                ;;
        esac
    done <<<"$dependencies"

    if [ -n "$bad_dependencies" ]; then
        echo "$file: macOS release binary depends on non-system runtime:${bad_dependencies}" >&2
        echo "release artifacts are single executables and may dynamically use only the operating system's own libraries" >&2
        exit 1
    fi

    echo "$file: macOS runtime dependencies are portable"
}

case "$platform" in
    linux-x86_64|linux-aarch64)
        validate_linux
        ;;
    macos-arm64)
        validate_macos
        ;;
    *)
        echo "unknown platform '$platform'" >&2
        exit 2
        ;;
esac
