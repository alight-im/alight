#!/bin/bash
# Install the Linux FUSE headers Cairn's release validation and binary builds
# compile against. Those bytes come from Ubuntu's package service rather than
# the tagged checkout, so an archive or mirror outage is environmental in the
# same way as a dropped dependency clone or artifact transfer. Retry the whole
# update/install pair once after a backoff; a genuine package or image
# breakage fails the retry exactly as it failed the first attempt, so the
# retry cannot mask a real release-input defect.
#
# Usage: install_cairn_fuse_headers.sh
# The retry backoff in seconds is RELEASE_RETRY_BACKOFF (default 20).
set -euo pipefail

if [ "$#" -ne 0 ]; then
    echo "usage: install_cairn_fuse_headers.sh" >&2
    exit 2
fi

install_headers() {
    apt-get update &&
        DEBIAN_FRONTEND=noninteractive apt-get install \
            -y --no-install-recommends libfuse3-dev
}

if install_headers; then
    echo "installed Cairn FUSE headers"
    exit 0
fi

echo "system package installation failed; retrying once after a backoff" >&2
sleep "${RELEASE_RETRY_BACKOFF:-20}"
if install_headers; then
    echo "installed Cairn FUSE headers after one retry"
    exit 0
fi

echo "could not install Cairn FUSE headers after two attempts" >&2
exit 1
