#!/bin/bash
# Builds the MeshScale control plane (management, signal, relay) as static
# Linux binaries and installs them on a server as systemd services.
#
#   MESHSCALE_DEPLOY_HOST   ssh destination, e.g. ubuntu@host   (required)
#   MESHSCALE_DEPLOY_KEY    ssh identity file                   (optional)
#   MESHSCALE_PUBLIC_HOST   address peers dial: an IPv6 literal or a name
#                           (required on first install; later runs keep it)
#   MESHSCALE_SWIFT_SDK     cross SDK (default x86_64-swift-linux-musl)
#
# The Swift toolchain must match the SDK's version; with swiftly, set
# MESHSCALE_SWIFT="swiftly run swift +<version>".
set -euo pipefail
cd "$(dirname "$0")/.."

host="${MESHSCALE_DEPLOY_HOST:?set MESHSCALE_DEPLOY_HOST}"
sdk="${MESHSCALE_SWIFT_SDK:-x86_64-swift-linux-musl}"
read -r -a swift <<< "${MESHSCALE_SWIFT:-swift}"
ssh_opts=(-o BatchMode=yes)
[[ -n "${MESHSCALE_DEPLOY_KEY:-}" ]] && ssh_opts+=(-i "$MESHSCALE_DEPLOY_KEY")

products=(meshscale-management meshscale-signal meshscale-relay)
for product in "${products[@]}"; do
  "${swift[@]}" build -c release --swift-sdk "$sdk" --product "$product"
done
bin="$("${swift[@]}" build -c release --swift-sdk "$sdk" --show-bin-path)"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
for product in "${products[@]}"; do cp "$bin/$product" "$stage/"; done
cp deploy/*.service deploy/remote-install.sh "$stage/"

remote="$(ssh "${ssh_opts[@]}" "$host" mktemp -d)"
scp "${ssh_opts[@]}" -q "$stage"/* "$host:$remote/"
ssh "${ssh_opts[@]}" "$host" \
  "cd '$remote' && sudo MESHSCALE_PUBLIC_HOST='${MESHSCALE_PUBLIC_HOST:-}' bash remote-install.sh; rm -rf '$remote'"
