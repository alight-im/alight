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

Decisions BO-057 (the application, its trust material, CPU probing) and
BO-058 (boot storage facts and the time signatures are checked at).

A refusal before ExitBootServices prints its section 35 code and one line
naming the reason, then returns an error status so firmware moves to its
next boot option. A refused boot set is charged to its slot first, and when
another selection is left the application restarts the machine instead
(decision BO-062). There is no x64 or rv64 application yet.
