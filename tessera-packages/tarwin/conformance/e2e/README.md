# End-to-end QEMU boot validation

Boots the Tarwin boot chain of specification section 6 on QEMU for aarch64,
x64 and rv64, from firmware start as far as the tree implements it, and
records the exact stage each boot stops at.

    ./run.sh                 # all three architectures, compared with boundaries.tsv
    ./run.sh aarch64         # one architecture
    ./run.sh --record        # rewrite boundaries.tsv from what the boots did
    ./run.sh --keep x64      # keep the work directory (console captures, logs)

`run.sh` fails when a boot stops anywhere other than its recorded boundary:
earlier is a regression, later means the record is out of date and is
rewritten with `--record` in the same request as the change that moved it.

## What runs

For each architecture `run.sh`:

1. **Assembles the signed boot set** (`assemble-boot-set.sh`) from the tree's
   own producers: the W0 kernel object, the Tarwin kernel image, its native
   signature under a fresh disposable QEMU-only identity, the boot-set archive
   and the archive's detached signature. Both signatures are verified again on
   the host. It is installed where tarboot reads slot A,
   `\EFI\TARWIN\BOOT-A.TIR` and `BOOT-A.SIG`.
2. **Builds the guest image** (`build-guest.sh`): tarboot's sources, unmodified,
   compiled as Embedded Swift for the bare-metal target and linked with
   `guest/Entry.swift` into the PE32+ image at the removable-media path
   (`\EFI\BOOT\BOOTAA64.EFI`, `BOOTX64.EFI`, `BOOTRISCV64.EFI`).
3. **Boots it under QEMU's EDK II firmware** (configuration `stock`; x64 also
   `secure-capable`, QEMU's Secure Boot build with no keys enrolled). The
   guest calls tarboot's firmware interface in the order of the production
   composition `enterMeasuredKernelOnUEFI` and writes one marker line per step
   on the firmware console. It stops where tarboot refuses and powers off.
4. **Boots the same boot set through tarboot's kernel-entering image**
   (configuration `signed-w0`, `tarboot/tests/FirmwareProbe`), the only image
   in the tree that authenticates a boot set in the guest and enters the
   kernel. Its runner compares the kernel's self-test result on the display.
5. **Evaluates** (`tarwin-boot-e2e`): reads the console capture, places the
   boot on the stage ladder below and compares it with `boundaries.tsv`.

The guest decides nothing: every verdict is tarboot's (`firmwareBootMode`,
`meetsFirmwareMinimum`, `locateTables`, `memoryMapSnapshot`,
`firmwareACPIVersion`, `readSelectedUEFIBootSetPair`, `readBootSeed`). The
evaluator only names which section 5.2 requirement an observed firmware
misses.

## Stages

| Stage | Specification |
| --- | --- |
| `firmware-start` | 6.1: firmware starts tarboot's image |
| `boot-services` | tarboot binds the firmware's boot services |
| `firmware-admission` | 5.2: UEFI 2.9, Secure Boot enforcing, ACPI 6.4 |
| `slot-selection` | 6.2 steps 1 and 2 |
| `boot-set-load` | 6.2 step 3 |
| `authentication` | 6.2 step 3: signature and security version |
| `measurement` | 6.2 step 4: PCR 8 and PCR 9 |
| `kernel-placement` | 6.2 step 5 |
| `firmware-exit` | 6.2 step 7 |
| `kernel-entry` | 6.6 |
| `kernel-core` | 6.1: boot-critical drivers, memory, scheduler |
| `early-processes` | 6.1: init, DeviceKit manager, boot-device drivers |
| `system-image` | 6.1: the TRFS system image is mounted |
| `system-services` | 6.1: init has started the system services |

## Recorded boundaries

`boundaries.tsv` holds one line per boot: architecture, configuration, last
stage reached, boundary stage, reasons. As recorded on QEMU 11.1.3 with its
bundled EDK II firmware:

**Production chain (`stock`, `secure-capable`): stops before
`firmware-admission` on all three architectures.** Firmware starts the image
and tarboot binds boot services, takes the memory map, finds the ACPI root
table, the display and a boot seed, and loads slot A's boot set and signature
(aarch64, x64). tarboot then refuses the firmware, as section 5.2 requires:

- EDK II reports UEFI revision 2.70 on all three; the minimum is 2.9.
- The stock builds publish no `SecureBoot`/`SetupMode` variables, so tarboot
  cannot read a Secure Boot state. The Secure Boot build (x64) is in setup
  mode with Secure Boot off until keys are enrolled.
- The ACPI FADT is version 6.3 on aarch64 and 3.0 on x64 (6.6 on rv64); the
  minimum is 6.4.

No EDK II release reports UEFI 2.9, so on QEMU this boundary is the
firmware's, not a missing subsystem. Past it the tree has a second boundary:
tarboot is a library, and no image calls `enterMeasuredKernelOnUEFI`. The
guest here ends at `firmware-admission` and reports `chain-ends` if a
firmware ever passes.

**Signed kernel entry (`signed-w0`):**

- aarch64: `boot-image-unbuildable`. The boot set assembles and verifies on
  the host, but `tarboot/tests/FirmwareProbe/run.sh` fails to compile
  `TarwinLoader` for the guest: `tarwin-loader` imports `TarwinSecurity`,
  which that script does not build as a module. When it builds and the
  kernel's self-test is confirmed, the boot reaches `kernel-core` and stops
  before `early-processes` (the W0 boot set holds a kernel and nothing else).
- x64: `no-kernel-entry-path`. The x64 kernel image and signed boot set
  assemble; the kernel-entering image exists for aarch64 only.
- rv64: `kernel-image-unbuildable`. `tessera/build/tarwin-stage0` has no rv64
  kernel object, so there is no boot set to sign. The rv64 guest image itself
  builds and boots.

## Requirements

- A swift.org toolchain with the Embedded Swift standard library for the
  three bare-metal targets (`swiftc` on PATH, or `EMBEDDED_SWIFTC`), with its
  clang and LLD.
- QEMU 8.1 or later with its bundled EDK II firmware: `qemu-system-aarch64`,
  `qemu-system-x86_64`, `qemu-system-riscv64` on PATH. The firmware is found
  in the directories QEMU itself searches, or in `QEMU_FIRMWARE`.
- `swtpm` (the signed kernel entry provisions a TPM counter).
- OpenSSL 3.5 or later with ML-DSA, as `openssl` on PATH or `OPENSSL`.
- For rv64, built EDK II BaseTools in `EDK_BASETOOLS` (`GenFw` turns the
  linked ELF into PE32+; LLVM has no RISC-V PE/COFF target).

`TARWIN_E2E_TOOLS` names a directory that keeps the host tool builds between
runs. All Swift builds run at lowered priority with two jobs.

## Host package

    nice -n 10 swift test -j 2 --filter BootChainEvidenceTests
    nice -n 10 swift run -j 2 -c release tarwin-boot-e2e benchmark

`BootChainEvidence` reads marker lines out of a console capture in one pass,
places a boot on the ladder and compares it with the ledger. The benchmark
reads captures of two sizes and fails if the rate drops as the capture
doubles.
