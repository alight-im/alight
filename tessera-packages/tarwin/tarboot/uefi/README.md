# tarboot as a PE32+ UEFI application

`tarboot` for UEFI systems (Tarwin.md sections 5, 6.2 and 6.6): the image
firmware starts from the EFI system partition under Secure Boot. The boot
logic is the `Tarboot` library; this folder holds what makes it a program.

- `aarch64/Main.swift`: the boot sequence. It observes the section 5.2 facts
  (Secure Boot, UEFI and ACPI versions, IOMMU coverage, TPM state, entropy,
  memory, boot storage), admits every CPU from its own registers, then runs
  `enterMeasuredKernelOnUEFI` through to the section 6.6 transfer.
- `aarch64/Entry.S`: register reads, PSCI calls, cache maintenance, leaving
  firmware's translation, kernel entry, the stack probe, and the trust
  material built into the image.
- `Support.swift`: firmware text console, loader working memory, access to
  the built-in trust material.
- `build.sh <aarch64> <output directory>`: builds `tarboot.efi`. It needs the
  release root and/or platform root and the train's revocation list
  (decision BO-057). Everything is compiled for strict alignment: after
  ExitBootServices the application runs with the MMU off, where an unaligned
  access faults (decision BO-063).
- `qemu/run.sh`: starts the image under EDK II on QEMU `virt` at EL2 from an
  NVMe disk, with swtpm holding Tarwin's NV indices (decision BO-054).
  Started directly, tarboot refuses that firmware for its UEFI 2.70 and ACPI
  6.3 (TARWIN-B0004).
- `qemu/platform`: a stand-in for firmware that meets section 5.2's version
  rows, for QEMU only and not part of tarboot. Firmware starts it; it reports
  UEFI 2.10 and ACPI 6.5 and has firmware load and start tarboot
  (`TARBOOT_PLATFORM_STANDIN=1` for `run.sh`; decision BO-066).
- `qemu/boot.sh <work directory>`: packs and signs a complete section 6.3
  boot set and boots it through the unchanged application, behind the
  stand-in with Secure Boot enforcing, to the test kernel of
  `../soc/qemu/kernel`. Passes when two boots reach `BOOT-TEST PASS` at
  different placements. Needs `EDK2_CODE`, an `EDK2_VARS` that enforces
  Secure Boot, `SECURE_BOOT_KEY` and `SECURE_BOOT_CERT` for a key in its
  `db`, and an OpenSSL with ML-DSA (`OPENSSL`).
- `qemu/slots.sh <work directory>`: section 6.5 on the same path, with the
  scenarios of `../soc/qemu/slots.sh`: slot tries and fallback across the
  cold restarts tarboot asks firmware for, the anti-rollback counter, the
  recovery set (on a second disk, the recovery volume) and the stop when
  nothing is bootable. Needs what `boot.sh` needs.

The TPM's anti-rollback counter on a UEFI machine is written by its own
index and write-locked by tarboot on every boot, because firmware closes the
platform hierarchy before it starts tarboot (decision BO-067).

Decisions BO-057 (the application, its trust material, CPU probing) and
BO-058 (boot storage facts and the time signatures are checked at).

A refusal before ExitBootServices prints its section 35 code and one line
naming the reason, then returns an error status so firmware moves to its
next boot option. A refused boot set is charged to its slot first, and when
another selection is left the application restarts the machine instead
(decision BO-062). There is no x64 or rv64 application yet.
