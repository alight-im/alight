#!/bin/bash
# Gate the release job on the explicit result of every job it depends on.
# The release job runs with `if: always()` so a failed or cancelled upstream
# leg cannot silently skip publication away — but that means this script is
# the verdict. Planning and validation must succeed outright. A platform
# build matrix may report `skipped` only when the plan produced an empty
# matrix for it: a non-empty matrix that never ran means binaries the plan
# promised are missing, and publishing anyway would create a partial
# release. Any other result — failure, cancellation, an unexpected skip —
# refuses publication.
#
# Usage: gate_release_results.sh
# Environment: PLAN, VALIDATE_LINUX, VALIDATE_MACOS carry job results;
# MACOS and LINUX carry the build-matrix results with MACOS_MATRIX and
# LINUX_MATRIX the planned matrices (`[]` when empty).
set -euo pipefail

failed=0

require_success() {
    name=$1
    result=$2
    echo "$name:$result"
    if [ "$result" != success ]; then
        failed=1
    fi
}

check_matrix_leg() {
    name=$1
    result=$2
    matrix=$3
    echo "$name:$result"
    case "$result" in
        success) ;;
        skipped)
            if [ "$matrix" != '[]' ]; then
                echo "$name was skipped despite a non-empty matrix" >&2
                failed=1
            fi
            ;;
        *) failed=1 ;;
    esac
}

require_success plan "${PLAN:-}"
require_success validate-linux "${VALIDATE_LINUX:-}"
if [ "${VALIDATE_MACOS+x}${MACOS+x}${MACOS_MATRIX+x}" != '' ]; then
    require_success validate-macos "${VALIDATE_MACOS:-}"
    check_matrix_leg build-macos "${MACOS:-}" "${MACOS_MATRIX:-}"
fi
check_matrix_leg build-linux "${LINUX:-}" "${LINUX_MATRIX:-}"

if [ "$failed" -ne 0 ]; then
    echo "release dependencies did not complete successfully; refusing publication" >&2
    exit 1
fi

echo "all release dependencies completed as planned"
