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
- `x64/Main.swift`: the same sequence for x64. Every CPU is admitted from
  its own CPUID leaves and VMX capability registers: firmware's
  multiprocessor services run the read on each application processor.
- `x64/Machine.swift`, `x64/Entry.S`: those reads; the section 6.6 entry
  state (tarboot's own four-level identity map of all memory, entered
  through a 32-bit segment so it also leaves five-level paging; every other
  processor reset to wait-for-SIPI by an INIT); kernel entry with `rdi`
  holding the boot information block; the trust material (decision BO-069).
- `Support.swift`: what both share: firmware text console, loader working
  memory, access to the built-in trust material, the refusal lines.
- `build.sh <aarch64|x64> <output directory>`: builds `tarboot.efi`. It
  needs the release root and/or platform root and the train's revocation
  list (decision BO-057). The aarch64 image is compiled for strict
  alignment: after ExitBootServices it runs with the MMU off, where an
  unaligned access faults (decision BO-063).
- `qemu/run.sh`: starts the image under EDK II on QEMU from an NVMe disk,
  with swtpm holding Tarwin's NV indices (decision BO-054): `virt` at EL2,
  or `q35` with `TARBOOT_ARCH=x64`. Started directly, tarboot refuses that
  firmware for its UEFI 2.70 and old ACPI (TARWIN-B0004). On x64 it then
  refuses QEMU's CPU, which has no CET (TARWIN-B0004 again): no emulated
  x64 CPU meets section 5.1, so the x64 application's path past admission
  is run by `../tests/X64TransferProbe` instead.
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
(decision BO-062). There is no rv64 application yet.
