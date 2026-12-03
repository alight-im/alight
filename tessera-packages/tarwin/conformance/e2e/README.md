# End-to-end QEMU boot validation

Boots the Tarwin boot chain of specification section 6 on QEMU for aarch64,
x64 and rv64, from firmware start as far as the tree implements it, and
records the exact stage each boot stops at.

    ./run.sh                 # all three architectures, compared with boundaries.tsv
    ./run.sh aarch64         # one architecture
    ./run.sh --record        # rewrite boundaries.tsv from what the boots did
    ./run.sh --keep x64      # keep the work directory (console captures, logs)

`TARWIN_E2E_SECONDS` bounds one boot (default 120),
`TARWIN_E2E_UEFI_SECONDS` a boot of tarboot's UEFI application (default 600)
and
`TARWIN_E2E_KERNEL_SECONDS` how long the composed kernel is given to publish
its last stage (default 20).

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
5. **Composes the kernel** (`compose-kernel.sh`) with the tree's own
   composition, `tessera/build/tarwin-kernel/build-kernel.sh`: every kernel
   package compiled as Embedded Swift in the kernel profile and linked into
   one Tarwin kernel image. Packages that do not compile in the kernel profile
   are left out (`TARWIN_KERNEL_PARTIAL=1`), and the boots of that image carry
   `kernel-composition-partial`. A module whose compile ended in a compiler
   crash or without a diagnostic is not counted as left out, and a
   composition that ended with neither an image nor a diagnostic (stopped
   from outside) is not counted as unbuildable: the composition is run again,
   and `run.sh` stops without a verdict if it ends the same way.
6. **Enters the composed kernel directly** (configuration `staged-kernel`, all
   three architectures) with the composition's own check, `boot-check.sh`:
   the image is staged as tarboot hands it over and entered under QEMU; the
   check reads the stage word the kernel publishes in its boot record
   (physical, virtual, established, memory, scheduled) and the exceptions it
   took. The composition's two conformance variants are composed and entered
   the same way (`compose-kernel.sh <arch> … preempt|probe`, the same kernel
   packages around another composition):
   - `preempt-probe`: two kernel threads that never yield, each waiting to
     see the other make progress. The kernel publishes the `preempted` stage
     once the timer has taken the processor from each of them repeatedly
     (sections 12.9 and 17).
   - `panic-probe`: one kernel-mode fault after the bootstrap. The kernel
     panics, writes the panic record and resets through firmware; the boot
     after the reset publishes the cause it found in the record (sections
     30.1 and 28.4).
7. **Boots the composed kernel through tarboot**, through each image tarboot
   has: the raw payload on aarch64 and rv64, the UEFI application on all
   three. `assemble-kernel-boot-set.sh` signs the composed kernel
   and the other members of a complete boot set (init, DeviceKit manager,
   LibTessera, the NVMe driver, `boot.json`, the system image root) under a
   fresh disposable identity and packs them with `tarboot-set`. Three chains
   run it, each with tarboot's own runner:
   - `soc-chain` (aarch64, rv64): tarboot's raw payload (`tarboot/soc`), the
     SoC chain of section 6.2 after a ROM and a first stage that its runner
     plays (on rv64, after OpenSBI).
   - `tarboot-uefi` (all three): tarboot's UEFI application
     (`tarboot/uefi`) under QEMU's EDK II, with an NVMe system disk and a
     TPM.
   - `secure-uefi`: the same application, unchanged, under an EDK II that
     enforces Secure Boot, the UEFI chain of section 6.1. `run.sh` makes a
     fresh disposable Secure Boot identity, enrolls it in a copy of QEMU's
     variable store as platform key, key exchange key and only accepted
     signer, and has tarboot's runner sign the images with it. On aarch64
     firmware starts tarboot's platform stand-in
     (`tarboot/uefi/qemu/platform`), which reports the UEFI and ACPI versions
     section 5.2 asks for and has firmware itself verify, load and start the
     application. x64 has no stand-in (no QEMU processor passes section 5.1
     behind it), so there firmware starts the application itself. rv64 has
     no stand-in either, and QEMU ships no EDK II with Secure Boot for its
     RISC-V machine: `SECURE_FIRMWARE_RV64` and `SECURE_FIRMWARE_RV64_VARS`
     name one, and without them the boot is not started
     (`secure-firmware-unavailable`).
   tarboot announces each step on the console and refuses with a section 35
   code (`TARWIN-Bnnnn`). After it installs the kernel it prints nothing more,
   so `observed-qemu.sh` stands in for the runner's QEMU and gives the
   machine a monitor socket; `tarwin-boot-e2e kernel-stage` stops the
   machine, translates the program counter to a physical address, saves the
   memory around it and finds the kernel's stage word there (all of memory if
   not), then lets it run or ends it.
8. **Evaluates** (`tarwin-boot-e2e`): reads the console capture or the
   observed stage, places the boot on the stage ladder below and compares it
   with `boundaries.tsv`.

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
| `kernel-bootstrap` | 7.6, 13.14: running at the randomized virtual base on the kernel's own tables, trap vectors installed (stage words `established`, `memory` and `scheduled`) |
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
firmware's, not a missing subsystem. The guest here ends at
`firmware-admission` and reports `chain-ends` if a firmware ever passes.

**tarboot's UEFI application (`tarboot-uefi`):** on aarch64 it stops at the
same place by its own verdict. EDK II starts the application from the NVMe
disk, it prints `tarboot`, then `TARWIN-B0004` and `Secure Boot state is
unreadable`, and returns to the firmware: reached `boot-services`, stopped
before `firmware-admission` (`mandatory-hardware-missing`). x64
and rv64 have an application too, and their boundary is the composition's
(below): there is no composed kernel to put in its boot set.

**tarboot's UEFI application under Secure Boot (`secure-uefi`):** on aarch64
this is the UEFI chain of section 6.2 end to end. Firmware, enforcing Secure
Boot, verifies and starts the platform stand-in, which reports UEFI 2.10 and
ACPI 6.5 and has firmware verify and start the application; tarboot admits
the platform (`tarboot: platform admitted`), selects the slot, loads,
authenticates and measures the complete boot set, places the composed
kernel, exits boot services and enters it. The application has no console
after it exits boot services, so it announces no installation: once the boot
processor is seen above the machine's memory (the kernel's virtual base) the
harness reads the stage the kernel published, and a published stage after
an admission and no refusal is the evidence for the steps between. The
kernel publishes `memory` and never `scheduled`: reached `kernel-bootstrap`,
stopped before `kernel-core` (`kernel-stopped-at-memory-stage`,
`kernel-composition-partial`), one stage short of the raw payload. The
kernel's scheduler stage starts the boot processor's timer through the
interrupt controller a device tree names
(`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift`,
`interruptControllerRegisters`); a UEFI handoff carries ACPI tables and no
device tree, so `startScheduler` returns and the kernel halts. What stands
in is the firmware's reported versions (the stand-in) and the early members
of the set. x64 and rv64 stop at the composition (below).

**tarboot's raw payload (`soc-chain`):** on aarch64 this is the furthest
boot through the whole chain. The payload is entered at EL2 after the played
ROM and first stage, admits the platform, selects slot A, loads and
authenticates the complete boot set, measures it, places the composed kernel
and enters it (`tarboot: kernel measured and installed`); the kernel then
publishes the `scheduled` stage, read out of the running machine: reached
`kernel-bootstrap`, stopped before `kernel-core` (`chain-ends`, and
`kernel-composition-partial`). The early members of the set (init, the
DeviceKit manager, LibTessera, the NVMe driver) are a stand-in image
(`guest/EarlyImage.S`) and the system image member is a hash: the tree
builds none of them as boot-set images, and the kernel starts no process.
rv64 runs the same chain after OpenSBI, and its boundary is the
composition's (below).

**The composed kernel entered directly (`staged-kernel`):** the composition
links only without the packages that do not compile in the kernel profile
(`kernel-composition-partial`; `run.sh` prints which). The boundary each
architecture reaches is in `boundaries.tsv`: a kernel that publishes the
`scheduled` stage (physical memory in the page allocator, the boot processor
on its placed stack and control block with its clock, local timer and run
queue, the bootstrap on a kernel thread the run queue chose) reached
`kernel-bootstrap` and stops before `kernel-core` (`chain-ends`: after its
scheduler stage the bootstrap thread sleeps; the composition starts no
boot-critical driver, kernel heap, secondary processor or first process
yet, so section 6.1's kernel step is not complete). One that stops earlier
names the stage it stopped at (`kernel-stopped-at-physical-stage`,
`kernel-stopped-at-virtual-stage`, `kernel-stopped-at-established-stage`,
`kernel-stopped-at-memory-stage`).

**The kernel's conformance compositions (`preempt-probe`, `panic-probe`):**
each is the composed kernel built in one of its two probe variants and
entered directly, as `staged-kernel` is, so it is placed where the
composition stops (`kernel-bootstrap`, before `kernel-core`) and never
further. What it adds is the reason. `preempt-probe` reports `chain-ends`
only when the kernel published its `preempted` stage (two kernel threads that
never yield, each preempted by the timer repeatedly) with no exception;
otherwise `preemption-unobserved` beside the stage it stopped at.
`panic-probe` reports `chain-ends` only when the kernel took the fault it is
built to take and, entered again over the same memory, recovered its own
panic record; otherwise `probe-fault-not-taken` or
`panic-record-unrecovered`. On aarch64 both probes pass (`chain-ends`,
`kernel-composition-partial`): the timer preempts both threads, and the
kernel faults, is reset and finds its panic record. `boundaries.tsv` holds
what each other boot reached.

**The kernel's conformance compositions (`preempt-probe`, `panic-probe`):**
each is the composed kernel built in one of its two probe variants and
entered directly, as `staged-kernel` is, so it is placed where the
composition stops (`kernel-bootstrap`, before `kernel-core`) and never
further. What it adds is the reason. `preempt-probe` reports `chain-ends`
only when the kernel published its `preempted` stage (two kernel threads that
never yield, each preempted by the timer repeatedly) with no exception;
`preemption-unobserved` when it got as far as the scheduler and no further.
`panic-probe` reports `chain-ends` only when the kernel took the fault it is
built to take and, entered again over the same memory, recovered its own
panic record; `probe-fault-not-taken` or
`panic-record-unrecovered` when it reached the scheduler without one of them.
A probe that stops before the scheduler names the stage it stopped at, as
`staged-kernel` does. On aarch64 both probes pass (`chain-ends`,
`kernel-composition-partial`): the timer preempts both threads, and the
kernel faults, is reset and finds its panic record. `boundaries.tsv` holds
what each other boot reached.

On x64 the composition now builds too, partial as on aarch64 (TarwinHV and
TarwinNet left out), and the kernel entered directly publishes `virtual` and
never `established`, with no exception taken: reached `kernel-entry`, stopped
before `kernel-bootstrap` (`kernel-stopped-at-virtual-stage`,
`kernel-composition-partial`). Both probe variants stop at the same stage, so
neither probe's own reason applies to them. The lines for x64 through
tarboot's UEFI application (`tarboot-uefi`, `secure-uefi`) and every rv64
line for the composed kernel still say `kernel-composition-unbuildable`:
they were recorded when the composition's stack-depth check refused both
architectures with `TARWIN-K0002`, and no run since the x64 composition
began to build has got as far as those boots. They are the last observation,
not a current one; the next recording run replaces them.

**Signed W0 kernel entry (`signed-w0`):** `kernel-image-unbuildable` on all
three architectures. `tessera/build/tarwin-stage0/kernel-object.sh` compiles
a fixed list of `TarwinMM` sources, and the allocator sources in it
(`AllocatorEntries.swift`, `AllocatorStructure.swift`, `BuddySet.swift`) now
need `RecordTable`, whose source the list does not name; its host tools also stop
on `posix_spawn_file_actions_addchdir_np` in `klf-swift`'s `KLFRuntime` on
Linux; rv64 has no kernel object at all. With no W0 boot set the `stock` boots report `boot-set-unavailable`.
When the object builds again, aarch64 goes on to tarboot's kernel-entering
diagnostic image and x64 stops at `no-kernel-entry-path`.

A Cairn workspace does not carry the executable bit, so `run.sh` starts
every script through its interpreter. tarboot's UEFI runner starts its build
script by path; `run.sh` runs it from a copy of tarboot with the bit set.

A boundary is the tree's, never the machine's. A compile that a signal ended
is run once more; a composition that ended without an image or a diagnostic
is run once more; a producer that built and cannot be found, or a tarboot
runner that ended without starting its machine, ends the run. In each case
`run.sh` exits 2 and records nothing if the step fails the same way again.
A source tree that went away during the run (a Cairn workspace whose daemon
restarted, which fails whatever was reading it) ends the run the same way:
`run.sh` holds its directory from the start, and gives no verdict once that
directory has stopped answering.

## Requirements

- A swift.org toolchain with the Embedded Swift standard library for the
  three bare-metal targets (`swiftc` on PATH, or `EMBEDDED_SWIFTC`), with its
  clang and LLD.
- QEMU 8.1 or later with its bundled EDK II firmware: `qemu-system-aarch64`,
  `qemu-system-x86_64`, `qemu-system-riscv64` on PATH. The firmware is found
  in the directories QEMU itself searches, or in `QEMU_FIRMWARE`.
- `swtpm` (the signed kernel entry provisions a TPM counter).
- OpenSSL 3.5 or later with ML-DSA, as `openssl` on PATH or `OPENSSL`.
- QEMU 10.1 or later for the composed kernel (`boot-check.sh` uses
  `-cpu max` features), `llvm-nm` (the toolchain's), `python3`, and for
  `tarboot-uefi` what tarboot's UEFI runner needs (`mtools`, `swtpm`).
- For `secure-uefi`, an EDK II code image for aarch64 `virt` built with
  Secure Boot, named by `SECURE_FIRMWARE_AARCH64` (QEMU's bundled build has
  none; distributions ship one as AAVMF), and `virt-fw-vars` (the
  `virt-firmware` Python package) and `sbsign` on PATH.
  On rv64 the same boot runs only when `SECURE_FIRMWARE_RV64` and
  `SECURE_FIRMWARE_RV64_VARS` name such a build and its variable store
  template for the RISC-V `virt` (QEMU bundles none).
- For rv64, built EDK II BaseTools in `EDK_BASETOOLS` (`GenFw` turns the
  linked ELF into PE32+; LLVM has no RISC-V PE/COFF target).

`TARWIN_E2E_TOOLS` names a directory that keeps the host tool builds between
runs. `run.sh` works from its own directory, so paths given in the
environment are absolute. All Swift builds run at lowered priority with two jobs.

## Host package

    nice -n 10 swift test -j 2 --filter BootChainEvidenceTests
    nice -n 10 swift run -j 2 -c release tarwin-boot-e2e benchmark

`BootChainEvidence` reads marker lines out of a console capture in one pass
(the guest's report or tarboot's console), finds the kernel's stage word in
saved memory with one read per page, places a boot on the ladder and
compares it with the ledger. The benchmark runs each at two sizes and fails
if the rate drops as the input doubles.
