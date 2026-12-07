import DocKit

/// Operator contract for the end-to-end QEMU boot validation harness of Tarwin specification section 6.
///
/// Converted from `tessera-packages/tarwin/conformance/e2e/README.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "End-to-end QEMU boot validation", path: "tarwin/boot/end-to-end-validation")
enum EndToEndBootValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Boots the Tarwin boot chain of specification section 6 on QEMU for aarch64,
        x64 and rv64, from firmware start as far as the tree implements it, and
        records the exact stage each boot stops at.

            bash ./run.sh                 # all three architectures, compared with boundaries.tsv
            bash ./run.sh aarch64         # one architecture
            bash ./run.sh --record        # rewrite boundaries.tsv from what the boots did
            bash ./run.sh --keep x64      # keep the work directory (console captures, logs)
            bash ./run.sh --only=shootdown-probe aarch64   # one configuration, with its prerequisites
            bash ./validate-section6.sh <work>             # the whole section 6 validation matrix
            bash ./validate-section6.sh <work> --print-plan --only=handoff x64
            bash ./check-composition-boundaries.sh <work>  # bootless kernel-artifact boundary check
            bash ./check-w0-boundaries.sh <work>           # bootless signed-W0 artifact check

        `--only` may be repeated or take a comma-separated list. A selected boot
        still builds what it depends on (the signed W0 set for the guest boots, the
        composed kernel for the tarboot chains); unselected boots do not run.

        `TARWIN_E2E_SECONDS` bounds one boot (default 120),
        `TARWIN_E2E_UEFI_SECONDS` a boot of tarboot's UEFI application (default 600)
        and
        `TARWIN_E2E_KERNEL_SECONDS` how long the composed kernel is given to publish
        its last stage (default 20). The hard-lockup probe needs the detector's
        20-second interval and reset after it: its bound is
        `TARWIN_E2E_LOCKUP_SECONDS` (default 40, or `TARWIN_E2E_KERNEL_SECONDS` when
        that is set). On an x64 machine that offers KVM, the x64
        kernel entries and tarboot's x64 UEFI chains default to the host processor
        through it (`BOOT_X64_CPU` overrides the first; `GUEST_CPU` or
        `TARWIN_E2E_ACCEL` the second), since QEMU's emulated x64 processors cannot
        meet section 5.1.

        `run.sh` fails when a boot stops anywhere other than its recorded boundary:
        earlier is a regression, later means the record is out of date and is
        rewritten with `--record` in the same request as the change that moved it.

        `check-composition-boundaries.sh` is the bootless artifact half of that
        freshness check. It composes the base kernel and every probe variant for the
        selected architectures and compares only the direct-kernel ledger entries
        whose artifact fact that composition decides. It does not infer a new boot
        boundary: when a kernel that was unbuildable now composes, the check fails
        until the QEMU boot is run and the new boundary recorded. Chains through
        tarboot are outside this check because their boundaries also depend on the
        boot set and tarboot image. Its composition objects and evaluator live in
        `TARWIN_E2E_TOOLS` when a containing validation run sets one, so the run does
        not compile the same kernel twice. The evaluator's verdict for every checked
        boot is written as machine-readable rows in `<work>/composition-validation.tsv`.

        `check-w0-boundaries.sh` is the same freshness check for the signed W0 boot
        set. It first proves the host OpenSSL can generate ML-DSA-65 keys; without
        that requirement there is no artifact verdict. It then assembles each
        architecture's signed W0 set with the tree's producers. A failure of the
        producer is the `kernel-image-unbuildable` artifact fact (including rv64's
        absent producer), while success makes that recorded boundary stale until the
        QEMU boot establishes the new one. Its verdict rows are written to
        `<work>/w0-validation.tsv`.

        `validate-section6.sh` is the one-command matrix for the whole boot section.
        It snapshots the tree once, then runs the bootless kernel and signed-W0
        artifact checks, the boundary boots above, the handoff scenarios, the slot
        scenarios, the soft-reboot probe, the recovery boot-set probe and the CPU
        bring-up probes for the selected architectures. Its `--only` areas are
        `composition`, `boot-chain`, `boot-config`, `handoff`, `slots`, `soft-reboot`,
        `recovery` and `cpu-bringup`;
        `--print-plan` prints the matrix rows selected without
        starting a machine. Every row ends in `<work>/section6-validation.tsv` as
        `passed`, `failed`, `no-verdict` or `implementation-boundary`. The current
        boundary causes are exact implementation boundaries, not skips:
        the UEFI recovery boot-set probe cannot be built because the recovery
        probe has only the raw-payload chain; on x64 it also needs the recovery
        kernel's missing x64 entry before its chain can be complete. The
        validator exits 1 when a runnable owner suite contradicts the implementation,
        2 when tools, firmware or the tree prevented a verdict, and 0 when every
        runnable validation passed with the boundaries recorded. A boundary is not a
        permanent skip: before recording one the validator checks the tree's own
        capability evidence (the recovery probe's chains and kernel entries). Once
        every capability a row needs appears, the row fails as
        `boundary-no-longer-exact` until the scenario is implemented and the matrix
        is updated in the same change.

        The host-suite runner wires the matrix as three script entries, each given a
        fresh work directory and the tools of a shared build machine:
        `boot.section6-chain` runs the boot-chain boundary boots,
        `boot.section6-scenarios` the boot-configuration, handoff and slot scenarios
        and `boot.section6-probes` the soft-reboot, recovery and CPU bring-up probes.
        The composition rows are the separate `platform.composition-boundaries` and
        `boot.w0-boundaries` entries, so no matrix row is run twice. A full area
        compile and boot cycle can outlast the runner's default per-entry bound;
        `TARWIN_HOST_SUITE_TIMEOUT_SECONDS` raises it and `TARWIN_E2E_TOOLS` names a
        persistent tool cache so a rerun does not recompile what it can reuse.
        """#)

        DocText("What runs").docHeading(1).tocID("what-runs")

        DocMarkdown(#"""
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
           (physical, virtual, established, memory, scheduled, heap, processors) and the
           exceptions it took. Which number the word carries for which stage is read
           from the declaration the kernel is composed from (`enum BootStage` in
           `tessera/build/tarwin-kernel/Sources/TarwinKernel/BootRecord.swift`); the
           harness knows the stages by name, so a kernel that gains a stage and
           renumbers the later ones is still read correctly, and a stage the harness
           has no name for is reported as `kernel-stage-unknown`, never taken for
           another. The composition's six conformance variants are composed and
           entered the same way (`compose-kernel.sh <arch> … preempt|probe|observe|guard|shootdown|lockup`,
           the same kernel packages around another composition):
           - `preempt-probe`: two kernel threads that never yield, each waiting to
             see the other make progress. The kernel publishes the `preempted` stage
             once the timer has taken the processor from each of them repeatedly
             (sections 12.9 and 17).
           - `panic-probe`: one kernel-mode fault after the bootstrap. The kernel
             panics, writes the panic record and resets through firmware; the boot
             after the reset publishes the cause it found in the record (sections
             30.1 and 28.4).
           - `observe-probe`: the preemption probe with the context-switch and
             interrupt trace classes on, then one kernel-mode fault. The boot after
             the reset finishes the probe again and publishes what it read in the
             log and trace tails of the previous boot's panic record (sections 28.1,
             28.2 and 28.4).
           - `guard-probe`: one allocation above 64 KiB from the kernel heap, its
             last byte written and then the byte after it, which lies in the
             allocation's guard page. Only a fault at that write leaves the panic
             record the boot after the reset finds (section 14.4).
           - `shootdown-probe`: memory of the heap's large range written on the boot
             processor and read on every other processor, each reached by a remote
             call. The kernel publishes the `crossProcessor` stage, frees the memory,
             then has the other processors read it again. Only withdrawing the page
             from every processor's cached translations makes that read the fault
             whose record the boot after the reset finds (section 18.3).
           - `lockup-probe`: processor 1 masks its interrupts and stops taking them
             once the machine is up. Only a healthy neighbour's timer interrupt
             finding the hard lockup, panicking the kernel and resetting it leaves
             the TARWIN-P0006 record the boot after the reset publishes (section
             30.2 item 2).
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
             application. On x64 the same unmodified stand-in builds as a PE32+
             application; no QEMU-emulated processor passes section 5.1 behind it,
             while the host-processor chain may. The rv64 stand-in uses the same
             flat PE32+ form as tarboot's rv64 application, but QEMU ships no EDK II
             with Secure Boot for its RISC-V machine: `SECURE_FIRMWARE_RV64` and
             `SECURE_FIRMWARE_RV64_VARS` name one, and without them the boot is not
             started (`secure-firmware-unavailable`).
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

        The branching rules of section 6.5 are not stages on that ladder: fallback
        spends a slot's tries over restarts, confirmation changes later behavior,
        anti-rollback refuses an older set, recovery is selected by request or key,
        and tarboot stops when nothing bootable remains. `slot-scenarios.sh` runs
        tarboot's own machine scenarios for those rules end to end and checks the
        console plus the protected slot variable and anti-rollback counter after
        each boot. It then runs the section 6.3 slot-binding machine scenario: the
        correctly signed slot-B set is presented as slot A (a valid signature and
        security version naming the wrong slot) while slot B keeps the same set.
        Slot A must spend all three tries on the mismatch, fall back once, enter
        the valid B set and leave the protected state spent exactly as the fallback
        rules require:

            bash ./slot-scenarios.sh soc aarch64 <work>     # raw payload chain
            bash ./slot-scenarios.sh soc rv64 <work>        # raw payload chain after SBI
            bash ./slot-scenarios.sh uefi aarch64 <work>    # Secure Boot UEFI chain
            bash ./slot-scenarios.sh uefi x64 <work>        # Secure Boot UEFI chain on the host processor

        The scenarios boot tarboot's boot-path test kernel, not the composed kernel:
        they validate slot selection, authentication refusal, rollback protection,
        recovery selection and kernel entry, while `boundaries.tsv` remains the
        record of how far the composed kernel continues the chain. The UEFI chain
        runs through tarboot's platform stand-in on aarch64, x64 and rv64; on x64 it
        needs the host processor through KVM, because QEMU's invented processors do
        not meet section 5.1. rv64 needs a Secure Boot EDK II build in
        SECURE_FIRMWARE_RV64 and its variable-store template in
        SECURE_FIRMWARE_RV64_VARS: QEMU's stock RISC-V firmware is not one.

        `handoff-scenarios.sh` runs tarboot's own machine scenarios for the rest of
        the section 6.2/6.6 handoff: two entries of the same kernel at different
        randomized placements, release/debug/developer/standard-installation
        security states and their measurement, the panic-record region and previous
        record across a reset, the framebuffer description, and on rv64 entry with
        landing pads and shadow stacks already in force:

            bash ./handoff-scenarios.sh soc aarch64 <work>     # raw payload chain
            bash ./handoff-scenarios.sh soc rv64 <work>        # raw payload chain after SBI
            bash ./handoff-scenarios.sh uefi aarch64 <work>    # Secure Boot UEFI chain
            bash ./handoff-scenarios.sh uefi x64 <work>        # Secure Boot UEFI chain on the host processor

        These scenarios also boot tarboot's boot-path test kernel rather than the
        composed kernel: they validate the handoff contract and the boot-set chain
        around it, while `boundaries.tsv` remains the record of how far the composed
        kernel continues. The x64 chain uses the same test kernel and the same host
        processor rule as the x64 slot scenarios.

        `boot-config-scenarios.sh` validates section 6.3's configuration admission on
        the raw-payload chain (aarch64 and rv64) and on the Secure Boot UEFI chain
        (aarch64, x64 and rv64):

            bash ./boot-config-scenarios.sh soc aarch64 <work>
            bash ./boot-config-scenarios.sh soc rv64 <work>
            bash ./boot-config-scenarios.sh uefi x64 <work>

        It uses tarboot's owner preparation to build the payload or application, the
        boot-path test kernel and signed members once, then packs several archives
        under the same disposable identity. Canonical empty and debug-flag
        configurations must enter the kernel from slot A (the debug boot is the
        positive control proving the signature's flag allowance is not simply a
        refusal of every flag). A configuration naming a kernel option (this train's
        signatures allow none), a noncanonical member order, an unknown flag, a
        repeated flag, a member outside the closed object, whitespace outside the
        canonical spelling, a noncanonical security-version integer or a
        noncanonical slot spelling must be refused on each of slot A's three tries.
        The correctly signed slot-B control then boots exactly once, and the
        protected state must be the spent-A/fallback-B state; a signature or
        anti-rollback diagnostic fails the scenario. Because every archive is
        validly signed by the same identity, those refusals cannot be mistaken for
        signature or anti-rollback failures. The raw chain names the malformed
        configuration on its console; the UEFI application has only its generic
        authenticated-set refusal there, so the positive controls, exact try count,
        fallback and protected state are what make the refusal specific. x64 has no
        raw-payload chain and is covered by the UEFI chain.

        `cpu-scenarios.sh` runs the architecture owners' bare-metal CPU bring-up
        probes for section 6.7 on one, several or all three architectures:

            bash ./cpu-scenarios.sh <work>                  # all three architectures
            bash ./cpu-scenarios.sh <work> aarch64 rv64     # a selection

        On aarch64 the probe starts CPU 1 through the production PSCI conduit and
        secondary entry, then validates the handoff, MPIDR, stack, PAC keys, SCTLR
        controls and CPU_OFF transition. On rv64 it starts hart 1 through SBI HSM
        into the production secondary entry, exercises its per-hart control and
        shadow-stack state in the kernel IPI protocol, and stops it again. On x64 it
        starts CPU 1 with the package's INIT/SIPI commands and proves the two-CPU
        control plane; the owner probe deliberately uses a harness trampoline because
        the processors it runs on lack supervisor shadow stacks, so that row is
        control-plane evidence and not a claim that the production x64 trampoline
        itself was exercised. The matrix row names that exact limitation.

        `soft-reboot.sh` runs the tree's QEMU soft-reboot probe for section 6.4
        rule 3 (and the section 29.3 sequence it depends on) on one, several or all
        three architectures:

            bash ./soft-reboot.sh <work>                  # all three architectures
            bash ./soft-reboot.sh <work> aarch64 x64      # a selection

        The probe is real end-to-end evidence of the mechanism as far as the tree
        implements it: the old kernel verifies the signed train and boot set,
        refuses damaged, unenrolled, rolled-back and processor-incompatible copies,
        measures the accepted boot set into PCR 12, parks and releases the second
        processor, enters the new kernel through the reserved trampoline, and the
        new kernel validates the handoff. Its exact boundary is that it is a probe
        composition: it is not linked into the composed kernel image, and no real
        services or applications take part in the save-and-stop phase. Before the
        matrix accepts a passing probe it rechecks the composed kernel's module
        list; once a `tarwin-update` module is linked there the row fails as
        `boundary-no-longer-exact` until production-chain validation replaces the
        probe boundary in the same change. The work
        directory holds the one-state tree snapshot and reusable host-tool builds;
        the owner probe itself streams the consoles and removes its temporary boot
        artifacts.

        `recovery-scenarios.sh` runs the tree's recovery boot-set probe for section
        6.5 rule 4 on aarch64 and rv64:

            bash ./recovery-scenarios.sh <work>                 # both machines
            bash ./recovery-scenarios.sh <work> aarch64         # one machine

        The probe is end-to-end evidence of recovery rather than a host-only model:
        tarboot authenticates, measures and enters the signed `BOOT-RECOVERY` set
        through the real boot-chain harness, the same recovery kernel booted as
        slot A serves nobody, and the recovery kernel driven over the machine's
        serial line repairs a damaged slot, restores it from its train, erases only
        after the credential is confirmed, reinstalls both slots and restarts. What
        changed is checked in the machine's memory through QEMU's monitor, not by
        trusting the host tool's output. The UEFI chains are exact implementation
        boundaries: the probe has no UEFI chain on any architecture, and x64 also
        has no recovery-kernel entry, so neither piece alone completes the x64
        recovery chain. The matrix rechecks all of that capability evidence before
        recording the boundaries.

        The guest decides nothing: every verdict is tarboot's (`firmwareBootMode`,
        `meetsFirmwareMinimum`, `locateTables`, `memoryMapSnapshot`,
        `firmwareACPIVersion`, `readSelectedUEFIBootSetPair`, `readBootSeed`). The
        evaluator only names which section 5.2 requirement an observed firmware
        misses.
        """#)

        DocText("Stages").docHeading(1).tocID("stages")

        DocMarkdown(#"""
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
        | `kernel-bootstrap` | 7.6, 13.14: running at the randomized virtual base on the kernel's own tables, trap vectors installed (stage words `established`, `memory`, `scheduled`, `heap` and `processors`) |
        | `kernel-core` | 6.1: boot-critical drivers, memory, scheduler |
        | `early-processes` | 6.1: init, DeviceKit manager, boot-device drivers |
        | `system-image` | 6.1: the TRFS system image is mounted |
        | `system-services` | 6.1: init has started the system services |
        """#)

        DocText("Recorded boundaries").docHeading(1).tocID("recorded-boundaries")

        DocMarkdown(#"""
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
        before `firmware-admission` (`mandatory-hardware-missing`). On x64 the
        application is started the same way and stops at the same boundary for
        another reason of its own: `TARWIN-B0004`, `a CPU lacks CET shadow stacks`
        (section 5.1; no CPU QEMU emulates has them). rv64 has an application too,
        and its boundary is the composition's (below): there is no composed kernel
        to put in its boot set.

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
        of the set. On x64 the harness boots the same unmodified stand-in in the
        secure chain, so firmware enforcing Secure Boot verifies and starts it and it
        has firmware verify and start the application. When tarboot appears without
        the stand-in's console report, the harness fails rather than mistaking a
        direct start for this chain. A host processor without the
        section 5.1 hardware is still refused as under `tarboot-uefi` (`TARWIN-B0004`,
        no CET shadow stacks): reached `boot-services`, stopped before
        `firmware-admission` (`mandatory-hardware-missing`); on a processor that meets
        the section the admission is the one the chain validates. rv64 stops at the
        composition (below).

        **tarboot's raw payload (`soc-chain`):** on aarch64 this is the furthest
        boot through the whole chain. The payload is entered at EL2 after the played
        ROM and first stage, admits the platform, selects slot A, loads and
        authenticates the complete boot set, measures it, places the composed kernel
        and enters it (`tarboot: kernel measured and installed`); the kernel then
        publishes the `heap` stage, read out of the running machine: reached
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
        `processors` stage (physical memory in the page allocator, the boot processor
        on its placed stack and control block with its clock, local timer and run
        queue, the bootstrap on a kernel thread the run queue chose, the kernel heap
        of section 14 established and answering the kernel's startup check, every
        processor firmware describes started and online) reached
        `kernel-bootstrap` and stops before `kernel-core` (`chain-ends`: after its
        processors stage the bootstrap thread sleeps; the composition starts no
        boot-critical driver or first process yet, so section 6.1's kernel step is
        not complete). One that stops earlier names the stage it stopped at
        (`kernel-stopped-at-physical-stage`, `kernel-stopped-at-virtual-stage`,
        `kernel-stopped-at-established-stage`, `kernel-stopped-at-memory-stage`,
        `kernel-stopped-at-scheduled-stage`, `kernel-stopped-at-heap-stage`).

        **The kernel's conformance compositions (`preempt-probe`, `panic-probe`,
        `observe-probe`, `guard-probe`, `shootdown-probe`, `lockup-probe`):**
        each is the composed kernel built in one of its six probe variants and
        entered directly, as `staged-kernel` is, so it is placed where the
        composition stops (`kernel-bootstrap`, before `kernel-core`) and never
        further. What it adds is the reason. `preempt-probe` reports `chain-ends`
        only when the kernel published its `preempted` stage (two kernel threads that
        never yield, each preempted by the timer repeatedly) with no exception;
        `preemption-unobserved` when it finished the composition's stages and no more.
        `panic-probe` reports `chain-ends` only when the kernel took the fault it is
        built to take and, entered again over the same memory, recovered its own
        panic record; `probe-fault-not-taken` or
        `panic-record-unrecovered` when it finished the composition's stages without
        one of them. `observe-probe` reports `chain-ends` only when the kernel
        published `preempted`, took its fault, recovered its panic record and read
        in the record's tails log entries ending in the record's cause and records
        of both trace classes; `panic-tails-unrecovered` when only the tails are
        missing, and the other probes' reasons for the steps before. `guard-probe`
        reports `chain-ends` as `panic-probe` does, by the same two observations: a
        write past the allocation that did not fault is `probe-fault-not-taken`.
        `shootdown-probe` reports `chain-ends` only when the kernel published
        `crossProcessor`, took the fault of a processor reading the freed memory
        and recovered its panic record; `cross-processor-unobserved` when the
        remote reads never completed, and the panic probe's reasons for the steps
        after them. `lockup-probe` reports `chain-ends` only when the boot after
        the reset reached the composition's processors stage and published a
        recovered panic record whose code is the hard-lockup diagnostic;
        `panic-record-unrecovered` when no record survived and
        `hard-lockup-unobserved` when the record or healthy boot does not show the
        lockup detector firing. A probe that stops before the composition's last stage names
        the stage it stopped at, as `staged-kernel` does. `boundaries.tsv` holds
        what each boot reached.

        On x64 the composition builds too, partial as on aarch64 (TarwinNet left
        out), and the kernel entered directly publishes `virtual` and
        never `established`, with no exception taken: reached `kernel-entry`, stopped
        before `kernel-bootstrap` (`kernel-stopped-at-virtual-stage`,
        `kernel-composition-partial`). The probe variants stop at the same
        stage, so no probe's own reason applies to them, except `shootdown-probe`,
        whose variant does not compile on x64: remote calls are composed for
        aarch64 and rv64 only, so the x64 shootdown boundary is
        `kernel-composition-unbuildable` until that architecture's processor start
        and remote-call mechanism exist.

        On rv64 the composition does not build, so every rv64 boot of the composed
        kernel is `kernel-composition-unbuildable`: with TarwinNet left out as on the
        other two, the composition's stack-depth check refuses the
        link with `TARWIN-K0002` (an indirect jump it cannot bound, in
        `TarwinPanic`'s cause encoding).

        **Signed W0 kernel entry (`signed-w0`):** `kernel-image-unbuildable` on all
        three architectures. `tessera/build/tarwin-stage0/kernel-object.sh` compiles
        a fixed list of `TarwinMM` sources, and the allocator sources in it
        (`AllocatorEntries.swift`, `AllocatorStructure.swift`, `BuddySet.swift`) now
        need `RecordTable`, whose source the list does not name; its host tools also stop
        on `posix_spawn_file_actions_addchdir_np` in `klf-swift`'s `KLFRuntime` on
        Linux; rv64 has no kernel object at all.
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

        **One state of the tree.** `run.sh` first copies what it builds from onto a
        local file system (`snapshot-tree.sh`: the Tarwin packages, the tessera build
        compositions and every package those reach through a `path:` dependency,
        each at its path below the repository root) and runs from the copy. A Cairn
        workspace is a mounted file system: its daemon restarting takes it away for
        a moment, which fails whatever was reading it, and a sync changes it under a
        run that takes hours, which would give boundaries of two trees in one
        record. Neither reaches the copy. The copy is in the tool directory and is
        brought up to date in place on the next run, so builds made from it stay
        valid. `--record` writes the copy's `boundaries.tsv` and puts it back in the
        tree when the run ends; if the tree is away at that moment the record is
        left in the work directory, its path is printed and `run.sh` exits 2. A tree
        that goes away while it is being copied, or whose copy holds a file the
        workspace has not downloaded (it reads as zero bytes), ends the run with no
        verdict (exit 2). `handoff-scenarios.sh` and `slot-scenarios.sh` use the
        same snapshot before they start their owner suites. `TARWIN_E2E_LIVE_TREE=1`
        runs on the tree itself.
        """#)

        DocText("Requirements").docHeading(1).tocID("requirements")

        DocMarkdown(#"""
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

        `TARWIN_E2E_TOOLS` names a directory that keeps the host tool builds and
        the copy of the tree between runs. `run.sh` works from its own directory, so paths given in the
        environment are absolute. All Swift builds run at lowered priority with two jobs.
        """#)

        DocText("Host package").docHeading(1).tocID("host-package")

        DocMarkdown(#"""
            nice -n 10 swift test -j 2 --filter BootChainEvidenceTests
            nice -n 10 swift run -j 2 -c release tarwin-boot-e2e benchmark

        `BootChainEvidence` reads marker lines out of a console capture in one pass
        (the guest's report or tarboot's console), finds the kernel's stage word in
        saved memory with one read per page, places a boot on the ladder and
        compares it with the ledger. The benchmark runs each at two sizes and fails
        if the rate drops as the input doubles.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
