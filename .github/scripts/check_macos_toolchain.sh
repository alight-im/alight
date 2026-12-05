#!/bin/bash
# Validate the macOS release runner's active Xcode toolchain without assuming
# an installation layout. The xcode-27 runner label is the environment
# contract: if the active developer directory does not resolve to an Xcode 27
# toolchain, the release must fail as misconfigured rather than discover or
# guess toolchain locations through machine-specific paths.
#
# Usage: check_macos_toolchain.sh
set -euo pipefail

if [ "$#" -ne 0 ]; then
    echo "usage: check_macos_toolchain.sh" >&2
    exit 2
fi

if ! version_output=$(xcodebuild -version 2>&1); then
    echo "xcodebuild -version failed; the macOS release runner's active Xcode toolchain is unusable" >&2
    printf '%s\n' "$version_output" >&2
    exit 1
fi

version=$(printf '%s\n' "$version_output" | awk 'NR == 1 && $1 == "Xcode" { print $2 }')
case "$version" in
    27|27.*)
        ;;
    *)
        echo "active Xcode toolchain is not Xcode 27 (reported '${version:-unknown}'); refusing a release build in a misconfigured runner" >&2
        exit 1
        ;;
esac

printf 'active Xcode toolchain is Xcode %s\n' "$version"
