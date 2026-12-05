#!/bin/sh
# Make the Secure Boot pieces boot.sh asks for (EDK2_VARS, SECURE_BOOT_KEY
# and SECURE_BOOT_CERT) out of any formatted EDK II variable store of the
# machine's architecture:
#
#   secure-boot-vars.sh <EDK II variable store template> <output directory>
#
# The template is any varstore image virt-fw-vars reads: the ms or blank
# `AAVMF_VARS` of a `qemu-efi-aarch64` package for aarch64 (padded to
# 64 MiB as distributions ship it), the x64 `OVMF_VARS` or `edk2-i386-vars`
# or the rv64 `edk2-riscv-vars` QEMU ships. Blank flash serves as well as
# one with Secure Boot material: the script enrolls its own platform key
# and key-exchange key, so a template's own keys are never needed. The
# output directory receives:
#
#   db.key / db.crt   a fresh disposable signing key pair, in PEM for sbsign
#   vars.fd           the template enforcing Secure Boot, db.crt in its `db`
#
# Run boot.sh with EDK2_VARS=<output directory>/vars.fd,
# SECURE_BOOT_KEY=<output directory>/db.key and
# SECURE_BOOT_CERT=<output directory>/db.crt. The platform key, key-exchange
# key and db all carry the disposable certificate: enforcement is what the
# chain tests, nothing here is a secret of anyone's, and the keys are made
# again on every run.
#
# Needs virt-fw-vars (the virt-firmware Python package) and openssl.
set -eu
usage='usage: secure-boot-vars.sh <EDK II variable store template> <output directory>'
template=${1:?$usage}
out=${2:?$usage}
command -v virt-fw-vars >/dev/null || {
  echo "secure-boot-vars.sh: virt-fw-vars not on PATH (pip install virt-firmware)" >&2; exit 2; }
[ -s "$template" ] || { echo "secure-boot-vars.sh: $template is missing or empty" >&2; exit 2; }
mkdir -p "$out"
umask 077
openssl req -new -x509 -newkey rsa:2048 -keyout "$out/db.key" -out "$out/db.crt" \
  -nodes -days 3650 -subj "/CN=tarboot-qemu-test-db/" 2>/dev/null
guid=$(python3 -c 'import uuid; print(uuid.uuid4())')
# The store the test hands to firmware must enforce Secure Boot already:
# tarboot refuses a machine whose Secure Boot is off. Enforcement needs a
# platform key — without one edk2 sits in setup mode and verifies nothing —
# so the script enrolls the disposable certificate as PK, KEK and db entry
# whatever the template carries. Templates formatted before edk2 made the
# SecureBootEnable variable's absence mean enabled carry it explicitly;
# newer ones do not, so the script writes it either way.
virt-fw-vars -i "$template" \
  --set-pk "$guid" "$out/db.crt" --add-kek "$guid" "$out/db.crt" \
  --add-db "$guid" "$out/db.crt" --set-true SecureBootEnable \
  -o "$out/vars.fd" >&2
printed=$(virt-fw-vars -i "$out/vars.fd" -p 2>/dev/null)
echo "$printed" | grep -q 'SecureBootEnable *: bool: ON' &&
  echo "$printed" | grep -q '^PK ' || {
  echo "secure-boot-vars.sh: $template does not enforce Secure Boot" >&2
  echo "secure-boot-vars.sh: use a formatted EDK II variable store of the machine's architecture" >&2
  exit 1; }
echo "secure-boot-vars.sh: EDK2_VARS=$out/vars.fd SECURE_BOOT_KEY=$out/db.key SECURE_BOOT_CERT=$out/db.crt"
