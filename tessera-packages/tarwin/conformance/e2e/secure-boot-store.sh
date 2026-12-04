#!/bin/bash
# Make the certificate and key of a fresh disposable Secure Boot identity,
# and a copy of a QEMU variable-store template with that identity enrolled as
# platform key, key exchange key and the one signer firmware accepts.
#
#   secure-boot-store.sh <output directory> <variable store template>
#
# Writes secure-boot.key, secure-boot.pem and secure-vars.fd in the output
# directory. Needs virt-fw-vars, sbsign, python3 and openssl on PATH (OPENSSL
# names another openssl).
set -euo pipefail

directory=${1:?usage: secure-boot-store.sh <output directory> <variable store template>}
template=${2:?usage: secure-boot-store.sh <output directory> <variable store template>}
openssl=${OPENSSL:-openssl}

command -v virt-fw-vars >/dev/null && command -v sbsign >/dev/null \
    || { echo "secure-boot-store.sh: needs virt-fw-vars and sbsign on PATH" >&2; exit 2; }
mkdir -p "$directory"
"$openssl" req -x509 -newkey rsa:2048 -nodes -days 2 \
    -subj "/CN=Tarwin end-to-end boot, QEMU only" \
    -keyout "$directory/secure-boot.key" -out "$directory/secure-boot.pem" \
    >"$directory/secure-boot.log" 2>&1 \
    || { cat "$directory/secure-boot.log" >&2; exit 2; }
owner=$(python3 -c 'import uuid; print(uuid.uuid4())')
virt-fw-vars --input "$template" --output "$directory/secure-vars.fd" \
    --set-pk "$owner" "$directory/secure-boot.pem" --add-kek "$owner" "$directory/secure-boot.pem" \
    --add-db "$owner" "$directory/secure-boot.pem" --secure-boot \
    >>"$directory/secure-boot.log" 2>&1 \
    || { cat "$directory/secure-boot.log" >&2; exit 2; }
