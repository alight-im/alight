#!/bin/bash
# Validate the Linux release runner's active Swift toolchain. The workflow's
# container image reference pins the intended compiler bytes, but the release
# still treats the active toolchain as evidence rather than assuming the pull
# resolved as intended: a wrong image, a malformed digest update or a runner
# override must fail before validation or build evidence is produced.
#
# Usage: check_linux_toolchain.sh
set -euo pipefail

if [ "$#" -ne 0 ]; then
    echo "usage: check_linux_toolchain.sh" >&2
    exit 2
fi

if ! version_output=$(swift --version 2>&1); then
    echo "swift --version failed; the Linux release runner's active Swift toolchain is unusable" >&2
    printf '%s\n' "$version_output" >&2
    exit 1
fi

version=$(printf '%s\n' "$version_output" | awk '
    $1 == "Swift" && $2 == "version" { print $3; exit }
')
target=$(printf '%s\n' "$version_output" | awk '
    $1 == "Target:" { print $2; exit }
')
if [ "$version" != 6.4.2 ]; then
    echo "active Swift toolchain is not Swift 6.4.2 (reported '${version:-unknown}'); refusing a release build in a misconfigured runner" >&2
    exit 1
fi
case "$target" in
    *linux*) ;;
    *)
        echo "active Swift toolchain does not target Linux (reported '${target:-unknown}'); refusing a release build in a misconfigured runner" >&2
        exit 1
        ;;
esac

printf 'active Linux Swift toolchain is Swift %s for %s\n' "$version" "$target"
