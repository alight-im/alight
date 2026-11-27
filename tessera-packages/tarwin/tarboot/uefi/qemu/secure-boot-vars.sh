#!/bin/sh
# Make the Secure Boot pieces boot.sh asks for (EDK2_VARS, SECURE_BOOT_KEY
# and SECURE_BOOT_CERT) out of an aarch64 EDK II variable store that has
# Secure Boot:
#
#   secure-boot-vars.sh <AAVMF_VARS with Secure Boot> <output directory>
#
# The template is the `AAVMF_VARS.ms.fd` of a `qemu-efi-aarch64` package
# (Debian and Ubuntu ship one; their plain `AAVMF_VARS.fd` is blank flash
# this cannot read). Any other aarch64 EDK II store with the Secure Boot
# variables formatted serves as well. The output directory receives:
#
#   db.key / db.crt   a fresh disposable signing key pair, in PEM for sbsign
#   vars.fd           the template with db.crt added to its `db`
#
# Run boot.sh with EDK2_VARS=<output directory>/vars.fd,
# SECURE_BOOT_KEY=<output directory>/db.key and
# SECURE_BOOT_CERT=<output directory>/db.crt. The machine's owner key and
# key-exchange key are the template's own; nothing here is a secret of
# anyone's, and the keys are made again on every run.
#
# Needs virt-fw-vars (the virt-firmware Python package) and openssl.
set -eu
usage='usage: secure-boot-vars.sh <AAVMF_VARS with Secure Boot> <output directory>'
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
# tarboot refuses a machine whose Secure Boot is off. Templates formatted
# before edk2 made the variable's absence mean enabled carry it explicitly;
# newer ones do not, so the script writes it either way.
virt-fw-vars -i "$template" --add-db "$guid" "$out/db.crt" --set-true SecureBootEnable \
  -o "$out/vars.fd" >&2
virt-fw-vars -i "$out/vars.fd" -p 2>/dev/null | grep -q 'SecureBootEnable *: bool: ON' || {
  echo "secure-boot-vars.sh: $template does not enforce Secure Boot" >&2
  echo "secure-boot-vars.sh: use the AAVMF_VARS.ms.fd of a qemu-efi-aarch64 package" >&2
  exit 1; }
echo "secure-boot-vars.sh: EDK2_VARS=$out/vars.fd SECURE_BOOT_KEY=$out/db.key SECURE_BOOT_CERT=$out/db.crt"
