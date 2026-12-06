import DocKit

/// Specification audit for §6, Boot. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 12691–13728.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§6 Boot — Partial", path: "tarwin/spec-audit/foundation/06-boot")
enum SpecAudit06Boot {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 12691–13728. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "12691-13728")
            .docAttribute("audit-source-sha256", "9dba8d03efe8990715cec9cefde904c0af60222c0acb39181154aeb9fc549ec7")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17348 (the change of 17348, BO-126; read, not run), §6.7. rv64
          publication over the SBI HSM `hart_start` transport is now gated on machine
          presence evidence read at admission. Exactly one base-extension
          `sbi_probe_extension` ECALL carries the HSM identifier in a0, the probe
          function in a6 and the base extension in a7; a nonzero error word or a
          successful zero value is exact failure evidence and consumes nothing because
          the probe is read-only, while a nonzero presence value is admitted one-shot.
          Publication or the secondary-startup drive over `.sbiHartStart` without that
          artifact fails before any machine-visible transition. This closes the
          mechanism-presence half of BO-125's doorbell composition; it is host-tested
          composition evidence, not physical SBI firmware or complete CPU bring-up
          acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "12693-12704")

        DocMarkdown(#"""
        Folded at 17235 (the change of 17226; read, not run), §6.5 with §29
          and §34. The hosted `boot.rollback` conformance case drives production
          anti-rollback admission and confirmed-slot floor advancement through
          tarwin-boot's secure-element mailbox driver over the hosted non-volatile
          monotonic counter. Only a confirmed slot whose boot-set authentication
          succeeds advances the floor; unconfirmed, unauthenticated or malformed
          state does not. An older authenticated image is rollback, spends its
          slot's tries without being entered and falls back to the confirmed slot,
          while the floor persists across a warm reset, never decreases and later
          moves only upward. This exercises the production state machine and mailbox
          transport on a host model. It is not secure-element hardware evidence
          and does not close the missing physical boot acceptance. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "12706-12718")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16201 and 16204; read, not run), §6.3 and
          §6.7. tarboot now implements the train 26.11.1 command-option signing policy
          already recorded as BO-095: release and user-platform boot-set signers may
          allow exactly the five assigned bits, debug-only console/log options remain
          constrained by the debug-image security bit, and unassigned bits are invalid
          rather than ignored. Kernel CPU publication is all-or-nothing in immutable
          firmware inventory order: the boot processor is published only because entry
          enabled its mandatory security features before the first kernel call, and
          each secondary only after exact startup, security-ready and kernel-entry
          transitions (BO-103). These are composition mechanisms and tests; no
          certified physical boot or complete CPU bring-up acceptance is claimed. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "12720-12731")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15922, 15929, 15974, 16002, 16125, 16134,
          16143, 16145, 16152 and 16160; read, not run), §6.1 and §6.6 with Appendix A.
          Boot-handoff ownership is now an extent-covering proof: the boot set,
          boot-information block, memory-map bytes and event log may be covered
          piecewise by adjacent map entries, while the independently owned extents
          remain pairwise disjoint (BO-101). The boot-evidence composition validates
          the hard-lockup probe, CPU bring-up scenarios and memory scans; separately,
          boot-service registration refuses duplicate live process or endpoint
          object identities, preflights registry capacity and preserves exact failure
          outcomes (IP-101). Platform integration scripts wire more of this evidence
          together, the tarboot TCG measurement test was corrected without changing the
          production measurement rule, and the xHCI mass-storage boot transport now
          composes storage pipes for a boot device. Most evidence is host or emulator
          composition; no certified physical boot or accepted train chain is claimed.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "12733-12747")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15760, AR-076; read, not run),
          §6.7. rv64 boot admission is fail-closed for supervisor control-flow
          integrity: the primary, secondary and suspend-resume entries verify
          that the requested Zicfilp landing-pad and Zicfiss supervisor-shadow-
          stack enforcement are effective before dependent kernel code runs, and
          firmware or hardware that ignores either mandatory enforcement enters
          the bad-boot path. Section 5 carries the detailed register evidence;
          this is admission evidence only, not a positive run on CFI-capable
          hardware. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "12749-12757")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15615, 15617, 15646 and 15656; read,
          not run), §6.1, §6.3 and §6.4. `tarwin-image/bootopts` gains the
          staged physical placement of the kernel load with its alignment
          evidence (`KernelStagedPlacement.swift`) and the firmware-table
          structure of the handoff-completeness reader
          (`HandoffCompleteness.swift`); tarboot's UEFI device-tree overlay
          application is now exercised on QEMU
          (`tarboot/uefi/qemu/platform/Main.swift`, `soc/qemu/kernel/Main.swift`,
          the uefi README); and the canonical boot-configuration member
          spellings are validated end to end on both tarboot chains with
          positive and negative signed archives (`conformance/e2e/boot-config-scenarios.sh`,
          E2E-007). Script and host evidence; nothing was booted here. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "12759-12771")

        DocMarkdown(#"""
        Folded at 15557 (the changes of 15543, 15553 and 15547; read, not
          run), §6.1, §6.3 and §6.4. The boot-configuration admission scenarios
          are now validated on the UEFI chains as well
          (`conformance/e2e/boot-config-scenarios.sh`, `validate-section6.sh`),
          extending the end-to-end driver of 15365 onto the enforcing chain.
          The new `tarwin-image/bootopts` package reads the kernel handoff in
          depth: the command-option bit assignments with their debug-only facts
          (`tarwin-image/bootopts/Sources/TarwinBootOpts/KernelOptionBits.swift:25`
          to `:65`) and a handoff-completeness reader. 15547 gives early service
          boot its chain driver: ordered startup with exact failure outcomes
          (`tarwin-ipc/services/Sources/TarwinIPCServices/BootChain.swift:8` to
          `:48`), death attribution and cycle-exact validation of the wiring.
          Host-tested mechanism and script evidence; no chain was executed here.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "12773-12786")

        DocMarkdown(#"""
        Folded at 15526 (the change of 15464; read, not run), the §6.4
          handoff. `tarboot`'s UEFI kernel boot now reserves the panic-record
          region through the firmware composition before the handoff map is
          sized (`tarboot/Sources/Tarboot/UEFIKernelBoot.swift:348`), carries
          the previous record's address into the boot information (`:349`) and
          publishes the region in the memory map handed to the kernel (`:594`),
          so the panic-record pin of §30 survives the exit from boot services
          instead of colliding with memory the map would otherwise offer. Boot
          composition evidence, host-tested; no firmware boot was run here. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "12788-12797")

        DocMarkdown(#"""
        Folded at 15432 (the changes of 15333, 15345/15401 and 15374; read,
          not run), §6.3, §6.4, §6.6 and §6.7. Boot-configuration admission now
          has an end-to-end scenario driver over tarboot's owner scripts
          (`conformance/e2e/boot-config-scenarios.sh`); the 15401 resolution was
          decision-record-only and is in §38. Raw payload and UEFI share one
          measured-overlay point: authenticated overlays are applied in boot-set
          order into the canonical tree copy, bounded by the same fixed 64 KiB
          room, with refusal before handoff (`tarboot/Sources/Tarboot/DeviceTreeOverlayStorage.swift:1`
          to `:35`). The QEMU boot check hands aarch64/rv64 the emulator's own
          device tree, runs rv64 as an AIA machine, documents x64 host-CPU
          admission and includes the composed processor population in the stage
          being checked (`tessera/build/tarwin-kernel/boot-check.sh:301` to
          `:446`). This is improved boot evidence in emulation/host scripts,
          not the full physical-fleet gate. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "12799-12812")

        DocMarkdown(#"""
        Folded at 15365 (the changes of 15284, 15288 and 15301; read, not
          run), §6.1, §6.3 and §6.4. `tarwin-ipc/services` gives early service
          boot a fixed constant-time registry keyed by name, endpoint and process,
          validated wiring data, one startup channel/message sequence and a
          privileged startup write (`tarwin-ipc/services/Sources/TarwinIPCServices/BootServiceTable.swift:54`
          to `:68`; `EarlyServiceBoot.swift:100` to `:126`). This is boot-service
          mechanism, not yet a kernel composition that starts the services. Soft
          reboot now carries the authenticated configuration's kernel-option word
          into the next boot-info block while the debug/security facts remain the
          new boot set's signed facts (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:90`
          to `:93`, `:229` to `:234`, `:333`). tvmm direct boots publish a bounded
          crypto-agile TCG event log of measurements they make in the boot loader's
          place (`tvmm/Sources/TVMM/EventLog.swift:1` to `:36`). No physical or
          QEMU end-to-end boot was run here. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "12814-12827")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15160 and 15185; read, not run).
          tarboot's splash is procedural, writes only visible pixels of the
          linear framebuffer and has an exact recognizer
          (`tarboot/Sources/Tarboot/BootSplash.swift:92`, `:131`); both QEMU boot
          scripts require the kernel-entry check to find it still present
          (`tarboot/soc/qemu/boot.sh:116` to `:123`,
          `tarboot/uefi/qemu/boot.sh:114` to `:125`). Read here, those are
          on-target handoff checks when the scripts run, not evidence that this
          audit ran them, and not a normative boot-progress requirement. On x64, processor
          enumeration now accepts an ACPI multiprocessor wakeup mailbox only when
          an ACPI NVS extent covers it and its command is Noop, and startup writes
          APIC ID, wakeup vector and command in order and waits for firmware to
          acknowledge (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:635`
          to `:659`, `:842` to `:888`); absent a usable mailbox the same copied
          trampoline is started by INIT-SIPI-SIPI (`:890` to `:957`), and the
          secondary checks its feature words against the boot processor before
          coming online (`:987` to `:1005`). The mechanism is now in the linked
          kernel composition, but this round found no new end-to-end multiprocessor
          boot evidence and did not boot it here. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "12830-12848")

        DocMarkdown(#"""
        Folded at 14948 (the changes of 14910 and 14922; read, not run): the
          section-6 end-to-end matrix now checks the freshness and consistency of
          the signed-W0 boot artifacts it consumes
          (`conformance/e2e/Sources/BootChainEvidence/W0Consistency.swift`,
          `check-w0-boundaries.sh`, carried in `validate-section6.sh`). This is
          harness hygiene for the boot-chain evidence — a stale artifact can no
          longer pass as a fresh boot — not new boot mechanism. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "12850-12856")

        DocMarkdown(#"""
        Folded at 14905 (the changes of 14801 and 14822; read, not run): the
          section-6 end-to-end validation matrix now checks boot-chain composition
          boundaries with the matrix's own tools
          (`conformance/e2e/check-composition-boundaries.sh`, pinned by
          `CompositionScriptTests`) and carries the check in the validation plan
          (`validate-section6.sh`, `ValidationPlanTests`). This is harness evidence
          that the boot-chain composition the matrix assembles is the one its
          scripts describe, not new boot mechanism: the §6.3 kernel-option,
          security-bit and splash gaps of the section entry stand. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "12858-12867")

        DocMarkdown(#"""
        Folded at 14593 (the change of 14535, AA-082; `swift test --filter
          secondaryEntry` run here, 2 passed), §6.7.
          `ArmSecondaryEntryLayout.validate`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/SecondaryEntry.swift:22`
          to `:38`) now takes the translation descriptor format and validates the
          handoff, stack top and machine-wide pointer-authentication key block
          against that format's physical output limit. The tests
          (`SecondaryEntryTests.swift:50` to `:75`) cover the 48-bit refusal,
          the 52-bit LPA2 admission, the key-block extent and the stack top's
          one-past-end boundary. **New composition defect:** the linked kernel's
          aarch64 start path was not updated for the new required `format:`
          argument — `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:586`
          to `:589` still calls `ArmSecondaryEntryLayout.validate` with no such
          argument, while the only definition requires it. The production kernel
          composition therefore has a source-level type error against the current
          architecture package; AA-082 is host-package mechanism evidence plus
          probe call-site updates, not a compiling linked-kernel composition. No
          kernel image rebuild is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "12870-12887")

        DocMarkdown(#"""
        Folded at 13808 (the changes of 13764 and 13796; read, not run), §6.7
          and §34 evidence hygiene. `TarwinKernelFirmware`
          (`tessera/build/tarwin-kernel/firmware/Sources/TarwinKernelFirmware/ACPITables.swift`)
          now implements the x64 static ACPI chain: validated RSDP
          (`acpiRootTable`, `:46`), root-directory child lookup (`acpiChildTable`,
          `:95`) and the MADT (`acpiMADT`, `:121`), with lengths, alignments and
          checksums proven before use and no allocation. Its own host tests include
          a bounded large-directory walk. **Gap:** a search finds no production use
          of `TarwinKernelFirmware` outside that nested package and the README, so
          the linked x64 kernel still does not enumerate processors through ACPI;
          this is a kernel-linkable mechanism, not composition. The end-to-end
          runner also accepts `TARWIN_E2E_WORK` for a named boot-validation work
          directory (`conformance/e2e/run.sh:96`) and has behavior tests for it.
          The previously recorded stand-in comment is now precise rather than
          stale: it explains that tarboot's owner offer remains aarch64-only while
          the x64 harness compiles the same stand-in unmodified for host-processor
          chains (`run.sh:520` to `:525`). No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "12889-12905")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13716, E2E-005; read, not run): the
          matrix part of the evidence-hygiene defect recorded at 13693 is corrected.
          The rv64 UEFI boundary is now `tarboot-platform-stand-in-has-no-rv64-target`,
          matching BO-092's aarch64/x64 owner target while retaining the exact rv64
          probe; the stale aarch64-only wording no longer appears in the section 6
          matrix. **Remaining evidence hygiene:** `conformance/e2e/run.sh:523` still
          says tarboot itself offers the stand-in for aarch64 only, although the
          owner target now includes x64. The same landing removed the malformed
          duplicate IM-042 row that had embedded a second E2E-004 row, so the
          central decision log has one IM-042 and one E2E-004. The boundary itself
          remains open: no rv64 platform stand-in or UEFI recovery chain exists.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "12907-12918")

        DocMarkdown(#"""
        Folded at 13693 (the change of 13665, BO-092; read, not run): tarboot's
          QEMU platform stand-in is now an owner PE32+ target for both aarch64 and
          x64, built by `tarboot/uefi/qemu/platform/build.sh` from the same source
          and compile line. The x64 Secure Boot chain uses it only on a host-processor
          machine because QEMU's emulated x64 processors still fail §5.1 admission;
          the stand-in does not broaden production tarboot admission. The x64 UEFI
          handoff/slot matrix rows remain boundaries because the boot-path test
          kernel has no x64 entry. **Evidence hygiene gap:** the matrix still names
          the rv64 boundary `tarboot-platform-stand-in-exists-for-aarch64-only`, and
          `conformance/e2e/run.sh:521` still says tarboot offers the stand-in for
          aarch64 only, although BO-092 and the owner script now include x64; the
          actual remaining boundary is the lack of an rv64 stand-in. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "12920-12932")

        DocMarkdown(#"""
        Folded at 13659 (the changes of 13624 and 13634, E2E-004; read, not run):
          recovery coverage in the section 6 matrix is now chain-specific. The
          raw-payload recovery probe still runs on aarch64 and rv64, while the UEFI
          rows are explicit boundaries: aarch64 has no UEFI recovery probe chain,
          rv64 stops at tarboot's aarch64-only platform stand-in, and x64 at the
          recovery kernel's missing entry. The aarch64 boundary is rechecked against
          the owner probe's chain selector and UEFI-named artifacts. This sharpens
          the negative evidence; it does not add a passing UEFI recovery boot. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "12934-12942")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13450, 13467, 13503, 13507 and 13567;
          read, the matrix itself not run here), the section 6 validation evidence.
          `conformance/e2e/validate-section6.sh` now treats the boot-boundary boots,
          tarboot's handoff and slot scenarios and the soft-reboot probe as one
          matrix over one tree snapshot (E2E-001), revalidates recorded boundaries
          rather than letting them become skips (E2E-002), and
          `recovery-scenarios.sh` adds the recovery boot-set probe: tarboot boots
          the signed `BOOT-RECOVERY` set on aarch64 and rv64 and the recovery
          kernel's repair, restore, credentialed erase, both-slot reinstall and
          restart are driven over the machine serial line and what the device did is
          checked in machine memory through QEMU's monitor (E2E-003). The
          x64 transfer probe and UEFI runner prefer KVM where the host offers it.
          **Boundaries the matrix itself records:** tarboot's boot-path test kernel
          has no x64 entry, the UEFI platform stand-in exists for aarch64 only, the
          recovery kernel
          has no x64 entry, and the soft-reboot probe is a probe composition rather
          than the production chain. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "12944-12960")

        DocMarkdown(#"""
        Folded at 13072 (BO-091, the change of 13014; read, not run), §6.6's
          framebuffer use for the boot splash. `drawBootSplash`
          (`tarboot/Sources/Tarboot/BootSplash.swift`) draws a static procedural
          two-by-two tessera mosaic into an accepted linear framebuffer in either
          Appendix A pixel format, writing only the visible width and never stride
          padding. Both boot paths call it before boot-set verification and
          measurement (`tarboot/Sources/Tarboot/UEFIKernelBoot.swift:299`,
          `tarboot/soc/Boot.swift:275`); a small, short or misaligned aperture is
          left untouched because decoration is not a boot failure. Host tests cover
          the geometry and pixels. **Gap:** no target or QEMU boot observed here
          proves the splash on a machine; the boot information contract itself is
          unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "12962-12973")

        DocMarkdown(#"""
        §6.2: UEFI path `tarboot/Sources/Tarboot/UEFIKernelBoot.swift`; SoC path
          `tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift`. The raw aarch64
          payload for SoC chains is `tarboot/soc` (`aarch64/Main.swift`, built by
          `soc/build.sh`; decisions BO-051 to BO-055). On QEMU `virt` at EL2 with
          swtpm (`soc/qemu/run.sh`) it admits the platform and both CPUs, selects the
          slot from the TPM, verifies the hybrid boot-set signature against the
          enrolled root and prints TARWIN-B0001 for a tampered set. `soc/qemu/boot.sh`
          packs a complete section 6.3 set (`tarboot-set`, decision BO-061), each
          image linked by `tarwin-image-link` and signed (`tarwin-image-sign`), and
          boots it: the payload admits the early images, measures, places and
          relocates the kernel and transfers under section 6.6 to a test kernel
          (`soc/qemu/kernel`) that checks EL2, MMU off, masked interrupts, the block
          through `readHandoff`, its physical and relocated virtual base and the
          held CPU, twice at different placements. The early images in that set are
          stand-ins and the kernel is the test kernel, not Tarwin. The PE32+
          application for aarch64 is `tarboot/uefi`
          (`aarch64/Main.swift`, built by `uefi/build.sh`; decisions BO-057, BO-058).
          Under EDK II on QEMU `virt` at EL2 with Secure Boot enforcing and swtpm
          (`uefi/qemu/run.sh`) firmware loads it only when signed, it reads the
          section 5.2 facts (Secure Boot, UEFI and ACPI versions, IORT coverage, TPM
          NV state, NVMe Identify of the boot disk) and admits both CPUs through
          PSCI. Started directly it refuses the machine with TARWIN-B0004, because
          the EDK II builds available here report UEFI 2.70 and ACPI 6.3.
          `uefi/qemu/boot.sh` (decision BO-066) starts it behind a QEMU-only platform
          stand-in that reports UEFI 2.10 and ACPI 6.5, on a machine whose IORT sends
          every requester ID through the SMMUv3: the unchanged application then
          selects slot A from the TPM, verifies and measures a complete signed set
          read from the EFI system partition, exits boot services, leaves firmware's
          translation and transfers under section 6.6 to the test kernel, which
          passes the same checks as on the raw payload, twice at different
          placements. `uefi/qemu/slots.sh` runs section 6.5 on the same path
          (decision BO-067): tries and fallback to the other slot across the cold
          restarts tarboot asks firmware for, a confirmed boot raising the TPM
          counter, a set below the counter refused, recovery from the recovery
          volume by fallback and by request, and tarboot handing back to firmware
          when nothing is bootable. Not run on that path: the composed Tarwin
          kernel, and firmware that meets section 5.2 by itself.
          The rv64 raw payload (`tarboot/soc/rv64`, BO-068) passes `boot.sh` and
          `slots.sh` of `tarboot/soc/qemu` with `TARBOOT_ARCH=rv64` on QEMU 10.1
          `virt` after OpenSBI; the composed Tarwin kernel has not been booted
          through it.
          The x64 application (`tarboot/uefi/x64`, BO-069) builds with
          `uefi/build.sh x64` and starts under EDK II on QEMU `q35` with Secure
          Boot enforcing (`uefi/qemu/run.sh`, `TARBOOT_ARCH=x64`), where it stops
          at the section 5.1 refusal. Its section 6.6 half (processors reset by
          INIT, tarboot's four-level identity map entered from four-level and
          from five-level paging, kernel entry with `rdi` = block) is run by
          `tarboot/tests/X64TransferProbe/run.sh` with 3 and 4 processors, and
          checked against QEMU's own register view. Not run: a signed boot set
          through the x64 application to a kernel, which needs a CPU QEMU does
          not emulate.
          The rv64 application (`tarboot/uefi/rv64`, BO-071) builds with
          `uefi/build.sh rv64` and starts under EDK II on QEMU 10.1 `virt`
          (`uefi/qemu/run.sh`, `TARBOOT_ARCH=rv64`), where it stops at the first
          section 5.2 refusal: that firmware has no Secure Boot and no TPM driver.
          Its section 5.1 and 6.6 half (every hart's evidence from MADT, RHCT, SBI
          and the hart's own `vlenb`; ExitBootServices; `satp` = 0; the other harts
          stopped per SBI HSM; kernel entry in HS-mode with `a0` = hart, `a1` =
          block) is run by `tarboot/tests/RV64TransferProbe/run.sh` with 4 harts.
          Not run: a signed boot set through the rv64 application to a kernel,
          which needs RISC-V UEFI firmware with Secure Boot and a TPM, and a CPU
          model at RVA23S64.
          UFS boot storage on UEFI (BO-073): when the image did not come from an
          NVMe namespace, `firmwareBootStorage`
          (`tarboot/Sources/Tarboot/FirmwareStorage.swift`) asks the UFS host
          controller on the image's device path (EFI_UFS_DEVICE_CONFIG_PROTOCOL)
          for the Device descriptor's version and the Geometry descriptor's raw
          capacity; tests `ufsVersionComesFromTheDeviceDescriptor`,
          `aUFSDescriptorOfAnotherKindOrCutShortIsNotRead`,
          `ufsCapacityIsTheWholeDeviceInHalfKilobyteUnits`,
          `onlyAnOrdinaryUFSLogicalUnitNodeNamesAUnit`,
          `ufsStorageMeetsTheHardwareRowOnlyFromVersionFourAndFullSize` (host).
          Gap: the firmware calls of that path have not run: neither EDK II
          build QEMU ships binds QEMU's `ufs` device, and there is no reference
          device.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "12974-13048")

        DocMarkdown(#"""
        §6.3: configuration parser `tarboot/Sources/Tarboot/BootConfiguration.swift`;
          member inventory (`tessera.init`, `devicekit.manager`, system image root
          hash) `tarboot/Sources/Tarboot/BootSetInventory.swift:165`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "13049-13051")

        DocMarkdown(#"""
        §6.4: PCR 8 and 9 `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:112`;
          PCR 10 `tarwin-boot/Sources/TarwinBoot/ProcessMeasurement.swift:34`; PCR 11
          and 12 indices `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:4`;
          DICE `tarwin-boot/Sources/TarwinBoot/Dice.swift:25`. On a machine, the
          boot-test kernel both QEMU boot runs enter (`tarboot/soc/qemu/kernel/Main.swift`)
          checks with `eventLogRecordsBootSet`
          (`tarwin-boot/Sources/TarwinBoot/FirmwarePCRReplay.swift`) that the event
          log it was handed records the SHA-256 of the boot set in memory on PCR 8
          and the configuration on PCR 9, each once (decision BO-074); host test
          `aLogRecordsTheBootSetOnlyWithItsDigestOnceAndInOrder`.
          The same kernel then reads PCR 8 and PCR 9 from the TPM and requires
          what the log replays to from the reset value (`registersHoldTheLog`,
          `replayMeasuredPCR`, `matchesFirmwarePCRs`; decision BO-075), finding the
          TPM in the device tree or, under UEFI, in the DSDT. Run at 5447 on QEMU
          10.1 against swtpm: raw payload aarch64 and rv64 (`soc/qemu/boot.sh`) and
          the UEFI application on aarch64 (`uefi/qemu/boot.sh`) print
          "ok   the TPM's PCR 8 and PCR 9 hold what the event log replays to".
          Not run: the UEFI application on x64 and rv64.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "13052-13069")

        DocMarkdown(#"""
        §6.5: tries and success flag `tarwin-boot/Sources/TarwinBoot/Slots.swift:4`,
          `BootSuccess.swift:16`; rollback counters
          `tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift:77`; a refused set
          is charged to its slot and the machine restarts into the next selection
          (`chargeRefusedBootSet`, `tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift`,
          decision BO-062). `tarboot/soc/qemu/slots.sh` runs fallback from a set
          with an invalid signature (B0001, B0003), refusal below the counter
          (B0002), the counter rising after a confirmed boot, and recovery selection
          on QEMU aarch64 with a recovery-slot copy of the test set. §6.5
          rule 4 ("A recovery boot set lives in its own partition, signed with the
          same chain, and can reinstall both slots"; also §30.3): the
          reinstallation is `reinstallSlot`
          (`tarwin-update/Sources/TarwinUpdate/RecoveryReinstall.swift:54`, UP-032,
          landed at 2641): it runs only when the boot information block's slot is
          recovery, takes the slot out of the boot order, formats its volume,
          writes the train's whole system image and boot set and arms the slot
          with three tries (`tests/TarwinUpdateTests/RecoveryReinstallTests.swift`,
          host). Gap: no recovery boot set is built, no image contains a program
          that calls `reinstallSlot`, and no release tool publishes the whole
          image and the per-slot manifests it reads.
          At 10344 the last of the three has a tool: `tarwin-train-publish`
          writes the whole image and a manifest for each slot (UP-052, section
          29's entry of that date). Nothing runs it, and the first two stand
          as written here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "13070-13093")

        DocMarkdown(#"""
        §6.2 rule 3, read at 2453: recovery by key combination, failed-boot
          counter or request `tarboot/Sources/Tarboot/FirmwareInput.swift` and
          `UEFIKernelBoot.swift:291` (Ctrl-R, `isTarbootRecoveryKey`,
          `FirmwareInput.swift:15`); on a SoC chain the chain's
          `tarwin,recovery-key` declaration (`SoCChainEvidence.swift`,
          `tarboot/soc/Boot.swift`, BO-078; `soc/qemu/slots.sh` "recovery key
          held"); leaving boot services
          `tarboot/Sources/Tarboot/FirmwareExit.swift`. No shell exists in
          `tarboot`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "13094-13102")

        DocMarkdown(#"""
        §6.6: entropy fields `tarwin-boot/Sources/TarwinBoot/BootInfo.swift:16`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "13103-13103")

        DocMarkdown(#"""
        §6.7: PSCI `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCIStart.swift:24`;
          x64 start-up `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:82` and
          the ACPI multiprocessor wakeup mailbox
          `tarwin-arch-x64/Sources/TarwinArchX64/CPUStart.swift:42`; rv64
          `tarwin-arch-rv64/Sources/TarwinArchRv64/SecondaryStart.swift:2`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "13104-13108")

        DocMarkdown(#"""
        Evidence on a target: one fixed, single-CPU Arm debug run entered the
          kernel at EL2 and extended PCR 10 (coverage.md). No signed `tessera.init`
          start on any architecture.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "13109-13111")

        DocMarkdown(#"""
        Re-read clause by clause at 2645. What stands beside the entries above:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "13112-13112")

        DocMarkdown(#"""
        §6.1 ("boot-critical drivers, memory, scheduler", "starts the early
            processes from the boot set", "mounts the system image (TRFS) through
            the boot-device driver", "init starts the system services"): the
            linked kernel does none of the four (Overall 1); the chain ends at the
            kernel's established stage.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "13113-13117")

        DocMarkdown(#"""
        §6.2 rule 1 ("built for each architecture as a PE32+ UEFI application
            and as a raw payload for SoC boot chains"): `tarboot/uefi` holds
            `aarch64` and `x64` (BO-069), `tarboot/soc` holds `aarch64` and
            `rv64` (BO-068); `tarboot/uefi/rv64` is the rv64 application
            (BO-071), a PE32+ image whose header is written by hand because no
            toolchain emits PE32+ for RISC-V. Gap: the composed x64 and rv64
            kernels are entered through `tarwin-image-stage`, not through
            `tarboot`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "13118-13125")

        DocMarkdown(#"""
        §6.3, members: `tessera.init`, `devicekit.manager`, `LibTessera`,
            `system.trfs.root`, the drivers in load order and up to sixteen
            members under `dtoverlays/` are authenticated by
            `tarboot/Sources/Tarboot/BootSetInventory.swift:166`, `:281`. "The
            device-tree overlays for the platform, if any": the raw payload
            copies the chain's tree into its arena (`tarboot/soc/Boot.swift:258`)
            and merges every overlay in member order before any image byte is
            written (`tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift:297`,
            engine `tarwin-boot/Sources/TarwinBoot/DeviceTreeOverlay.swift`,
            decision BO-070); an overlay that does not apply refuses the boot
            set (`:380`). Evidence: `DeviceTreeOverlayTests`,
            `soCKernelBootHandsOverTheTreeWithTheBootSetOverlaysMerged`, and the
            QEMU test kernel requiring the overlay's node
            (`tarboot/soc/qemu/kernel/Main.swift`). Gap: under UEFI the platform
            description is ACPI, a firmware-published device tree is passed
            through unchanged and overlays are authenticated and measured but
            not applied (BO-070).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "13126-13142")

        DocMarkdown(#"""
        §6.3 slot rule: `tarboot/Sources/Tarboot/BootConfiguration.swift:57`,
            `:59` (`slotMismatch`), charged to the slot by `chargeRefusedBootSet`
            at `UEFIKernelBoot.swift:310`, `:390` and `soc/aarch64/Main.swift:131`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "13143-13145")

        DocMarkdown(#"""
        §6.4 rule 1, DICE: `deriveDiceCompoundID` is called by
            `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:223`. On the
            raw payload with a secure element the derivation is the part's own,
            with the same input (`measureSoCBootSet(secureElement:)`,
            `tarboot/Sources/Tarboot/SoCSecureElement.swift`, BO-080); the
            hosted element's attestation check and measurement chain confirm
            the input in `tarboot/tests/SecureElement`. §6.5 rule 3 ("or the
            secure element"): `advanceConfirmedBootFloor(for:store:secureElement:)`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "13146-13153")

        DocMarkdown(#"""
        §6.4 rule 2 ("The kernel extends PCR 10 with each early process's
            image hash before running it"): the one caller of `measureEarlyProcess`
            outside tests is `tessera/build/tarwin/Sources/TarwinW1Bootstrap/InitMeasurement.swift:37`
            (`measureAuthorizedQEMUInit`, the W1 bootstrap, `tessera.init` only);
            the linked kernel of `tessera/build/tarwin-kernel` measures no process
            and starts none. ("and PCR 11 with the system image snapshot's root
            hash before mounting it"): `measureSystemSnapshotRoot` is called only
            by `tarwin-update/Sources/TarwinUpdate/Measurement.swift:46`
            (`measureSystemRoot`, the measure step of a live activation's mount);
            no boot path mounts a system image, so none measures one.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "13154-13163")

        DocMarkdown(#"""
        §6.4 rule 3: `measureSoftRebootBootSet` behind
            `tarwin-update/Sources/TarwinUpdate/Measurement.swift:58`
            (`extendPCR12`); see §29.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "13164-13166")

        DocMarkdown(#"""
        §6.5 rule 2 ("`tessera.init` sets the success flag once the system
            services are up"): `confirmRuntimeBootSuccess`
            (`tarwin-boot/Sources/TarwinBoot/BootSuccess.swift:16`) has no caller
            outside tests: no system call or kernel composition reaches it, and
            there is no `tessera.init`. On QEMU the confirmation in
            `tarboot/soc/qemu/slots.sh` is the test's own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "13167-13172")

        DocMarkdown(#"""
        §6.5 rule 3: the floor is read and raised by
            `tarboot/Sources/Tarboot/FirmwareCounter.swift:26`, `:39` and
            `ProtectedBootAdmission.swift:279` (`advanceConfirmedBootFloor`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "13173-13175")

        DocMarkdown(#"""
        §6.6, the block's contents: every field the paragraph lists is in
            `BootInfo` (`tarwin-boot/Sources/TarwinBoot/BootInfo.swift:4`: map,
            `rsdp` or `deviceTree`, `uefiTable`, framebuffer with its geometry,
            `bootSet` and size, eight entropy words, the event log, `slot`,
            `security`, `kernelVirtual` and `kernelPhysical`), with `options` and
            `panicRecord` beside them (Appendix A.1). The entry states are checked
            by `AArch64EntryState.swift`, `X64EntryState.swift` and
            `RV64EntryState.swift` of the same package.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "13176-13183")

        DocMarkdown(#"""
        §6.7 ("Each CPU enables its security features ... before it runs any
            other kernel code"): the secondary entries do so in assembly before
            their first call into Swift: aarch64 PAN, the PAC keys and the BTI and
            PAC enables of `SCTLR_EL2`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:267`), x64
            the boot CPU's `CR4` and supervisor CET
            (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:317`, `:336`), rv64
            `senvcfg` and SUM (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:248`;
            the machine-mode half of Zicfilp and Zicfiss is open question 12's
            subject). Gap: the linked kernel starts no secondary CPU
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:201`:
            "This composition starts none"), so these paths run only in the
            architecture packages' own QEMU probes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "13184-13196")

        DocMarkdown(#"""
        Folded at 3525 (QE-008 to QE-011, the change of 3100; BO-069, the
          change of 3074, whose entries in sections 5 and 6 above were read
          against `tarboot/uefi/x64` and `tarboot/tests/X64TransferProbe` and
          stand as written; read, not run). §6.1 and §6.2 as one chain: the
          end-to-end harness has a configuration `secure-uefi`
          (`conformance/e2e/run.sh`, its README "What runs" item 7): an EDK II
          that enforces Secure Boot with a disposable identity enrolled as
          platform key, key exchange key and only signer starts tarboot's
          platform stand-in (BO-066), which reports the versions §5.2 asks for
          and has firmware verify and start the unmodified aarch64 application;
          tarboot admits the platform, selects the slot, loads, authenticates
          and measures a complete boot set whose kernel is the composed one,
          signed under a disposable identity
          (`assemble-kernel-boot-set.sh`), exits boot services and enters it.
          `boundaries.tsv:19` records `aarch64 secure-uefi kernel-bootstrap
          kernel-core chain-ends,kernel-composition-partial`: the kernel
          published its `memory` stage. This is the first recorded boot in
          which the linked kernel is entered by tarboot from a signed boot set
          on the UEFI path (the raw payload did so already, `:12`), and it
          supersedes Overall 1's "staged by `tarwin-image-stage`, not booted
          through `tarboot`" for aarch64. **Gaps that stand:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "13197-13217")

        DocMarkdown(#"""
        The steps between admission and kernel entry are credited, not
            observed (QE-011): the application has no console after it exits
            boot services, so a stage word published after an admission line and
            no refusal stands for slot selection, load, authentication,
            measurement, placement and exit. The harness does not read the TPM's
            PCR 8 and 9 or the event log on this path.
            `tarboot/uefi/qemu/tarwin.sh` now runs the same boot from tarboot's
            own tree (the unchanged application, Secure Boot enforcing, behind
            the stand-in) and reads the stage through the QEMU monitor
            (`TARBOOT_INSPECT` of `uefi/qemu/run.sh`): with a composed aarch64
            kernel on QEMU 10.1 it reads `stage 4` twice, at two different
            virtual bases. It is the same credit, not an observation of the
            steps.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "13218-13230")

        DocMarkdown(#"""
        The composed aarch64 kernel entered this way idles at `memory` and
            goes no further, where the raw payload's boot goes on to the
            scheduler: the application hands over ACPI and no device tree, and
            the kernel composition finds its interrupt controller only in a
            device tree (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift`,
            `DeviceMemory.swift`). A gap of the composition, not of what
            tarboot hands over (§6.4, decision BO-070).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "13231-13237")

        DocMarkdown(#"""
        What stands in: the firmware's reported UEFI and ACPI versions (the
            stand-in reports UEFI 2.10 and ACPI 6.5; the EDK II under it reports
            2.70 and 6.3, which the `stock` rows still refuse), the early
            members of the boot set (init, the DeviceKit manager, LibTessera and
            the NVMe driver are tarboot's stand-in image; the system image
            member is a hash), and the signing identities. The kernel starts no
            process, so the boot ends where the directly staged one does.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "13238-13244")

        DocMarkdown(#"""
        The harness has not followed tarboot to the other architectures:
            `boundaries.tsv:15` and `:20` record `x64 tarboot-uefi` and
            `x64 secure-uefi` as `no-kernel-entry-path`, and `:17` records
            `rv64 soc-chain` the same way, and its README says "tarboot has no
            x64 or rv64 image yet" and "rv64 has no payload"
            (`run.sh:466`: "tarboot has neither a raw payload nor a UEFI
            application for rv64"). The rv64 raw payload exists
            (`tarboot/soc/rv64`, BO-068, section 5 above) and since 3074 the
            x64 application (`tarboot/uefi/x64`, BO-069). So those three rows describe the
            harness, not the tree; the x64 application would end at its §5.1
            refusal on any emulated processor (section 5 above), the rv64
            payload has a runner of its own (`tarboot/soc`, `boot.sh`) that the
            harness does not call.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "13245-13257")

        DocMarkdown(#"""
        §6.6, §6.7 at 5274 (IM-026; read at 5284, nothing run). The composed
          kernel now publishes stage word 5 (`scheduled`,
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/BootRecord.swift:43`)
          where it published 4, and 6 in the preemption variant. Two observers
          of that word on main were not changed with it:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "13258-13262")

        DocMarkdown(#"""
        **Gap (evidence):** the end-to-end harness decodes stages 1 to 4 and
            reads any other number as unknown
            (`conformance/e2e/Sources/BootChainEvidence/KernelStage.swift:29` to
            `:33`); an unknown stage ends the chain at `kernelEntry` with
            `kernelStageUnknown` (`:69`), below the `kernelBootstrap` it
            reported for stage 4. So a kernel built from main at 5274 or later
            and entered by `tarboot` through that harness is reported as having
            got less far than the kernel of 5273, although it got further. The
            aarch64 results recorded above for 3100 and 3525 ("to the same
            `memory` stage") describe kernels before 5274. Not run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "13263-13272")

        DocMarkdown(#"""
        `tarboot/soc/qemu/tarwin.sh` passed only on `stage 3` until 5447 and
            so failed on every kernel since 2604. It now passes at the established
            stage or a later one and follows `TARBOOT_ARCH`. Run at 5447 on QEMU
            10.1 with a composed aarch64 kernel linked from main that day: two
            boots through the raw payload, `stage 5` (`scheduled`) at two
            different virtual bases.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "13273-13278")

        DocMarkdown(#"""
        rv64, §5.1 "Zicfiss and Zicfilp in supervisor mode": until 6113
            `tarboot` admitted a hart on the two extensions alone, and the
            composed rv64 kernel entered through it took an illegal instruction on
            its first shadow-stack store under QEMU 10.1's OpenSBI (v1.5.1, no
            firmware-features extension), where nothing can switch supervisor
            shadow stacks on. Each hart is now admitted only when landing pads and
            shadow stacks are in force for supervisor mode or its SBI firmware
            will grant them (decision BO-076): `tarboot_supervisor_integrity`
            (`tarboot/soc/rv64/Integrity.S`) observes the hart and asks firmware,
            on the boot hart and on every other hart in its SBI HSM probe;
            `rv64SupervisorIntegrityEvidence` and `admitRV64ProcessorEvidence`
            (`tarboot/Sources/Tarboot/RV64ProcessorAdmission.swift`) reduce and
            judge it. Tests `supervisorIntegrityIsWhatTheHartEnforcesOrItsFirmwareWillGrant`,
            `supervisorIntegrityIsUnavailableWhereNothingCanSwitchItOn`,
            `rv64BootAdmissionNeedsBothIntegrityFeaturesInSupervisorMode`. Run on
            QEMU 10.1 `virt`, `-cpu max`: under OpenSBI 1.7 (`TARBOOT_SBI`)
            `soc/qemu/boot.sh` passes with two harts, `tests/RV64TransferProbe`
            reports both features grantable on each of four harts, and
            `soc/qemu/tarwin.sh` with a composed rv64 kernel linked from main on
            2026-12-03 reaches `stage 5` twice at different bases; under QEMU's
            own OpenSBI the probe reports both unavailable on every hart and
            `boot.sh` ends in TARWIN-B0004 ("firmware gives supervisor mode no
            landing pads or shadow stacks").
            The "in force" case: `tarboot`'s rv64 images carry landing pads
            (decision BO-079; `soc/build.sh`, `uefi/build.sh`, checked by
            `soc/rv64/landing-pads.sh`), and the kernel is entered through a
            register that is no link register, so an enforcing hart demands a
            landing pad of the kernel's first instruction. Run on QEMU 10.1
            `virt`, `-cpu max`, OpenSBI 1.7: `soc/qemu/boot.sh` boots a fourth
            time behind `soc/qemu/integrity-stage.S`, a chain stage that has
            firmware switch both features on for supervisor mode before it jumps
            to `tarboot`; the test kernel reaches `BOOT-TEST PASS` and reports
            both enforced as it was entered (its own probe takes the
            software-check exception a missed landing pad raises), and neither on
            the boots without the stage. With `TARBOOT_INTEGRITY=in-force`
            `soc/qemu/tarwin.sh` enters the composed rv64 kernel linked from main
            on 2026-12-03 the same way, and it reaches `stage 5` twice at
            different bases; `tests/RV64TransferProbe` passes built with landing
            pads.
            **Gap:** the UEFI application's refusal for this fact
            (`uefi/rv64/Machine.swift`, `hartShortfall`) is reached only through
            the transfer probe, since QEMU's EDK II is refused earlier, and no
            UEFI firmware here runs an application with landing pads enforced.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "13279-13321")

        DocMarkdown(#"""
        §6.7: no secondary processor is started
            (`kernelSecondaryBootstrap` halts, `ArchAarch64.swift:355`); the
            gap above stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "13322-13324")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 5516 (last re-read at
          2645). The rv64 kernel image was rebuilt from main at 5516 (result
          under §6.1 below; not booted: the machine's QEMU is 6.2 and
          `boot-check.sh` needs 10.1). Nothing else was run. What changed and
          what was not recorded before:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "13325-13329")

        DocMarkdown(#"""
        §6.1 ("boot-critical drivers, memory, scheduler"): the linked
            kernel has memory and, since 5274, the boot processor's scheduler
            (stage 5, `tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:293`).
            It still starts no boot-critical driver, no early process, mounts
            nothing and has no `tessera.init`: the last three lines of the
            chain are run by nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "13330-13335")

        DocMarkdown(#"""
        §6.1, the composed image on rv64: `build-kernel.sh rv64` with
            `TARWIN_KERNEL_PARTIAL=1` compiles 45 of the 46 modules, links, and
            **passes the stack-depth check** ("stack depth 4080 of 24576 bytes,
            deepest from tarwin_rv64_kernel_entry; 309 functions, 656 call
            edges"); `stack-depth-rv64.annotations` has 39 lines where section
            34 counted 21 at 4943. So rows `:16` and `:17` of
            `conformance/e2e/boundaries.tsv` (`rv64 staged-kernel` and
            `rv64 soc-chain`, both `kernel-composition-unbuildable`) describe a
            tree before 5516 and have not been recorded again. `TarwinNet` is
            the one module left out: its kernel-profile compile reports 838
            errors, all of them allocating types under `-no-allocations`, and
            without `TARWIN_KERNEL_PARTIAL=1` the build stops there (§1.4
            rule 2, recorded in section 1). The x64 image was not rebuilt
            in this round (its build was started and stopped unfinished, the
            machine being shared); whether it passes its stack-depth check at
            5516 is not known here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "13336-13351")

        DocMarkdown(#"""
        §6.1, the harness against the tree: `conformance/e2e/run.sh:483`
            still says "tarboot has a raw payload and no UEFI application for
            rv64" and records `rv64 tarboot-uefi` and `rv64 secure-uefi` as
            `no-kernel-entry-path` (`boundaries.tsv:18`, `:21`);
            `tarboot/uefi/rv64` has been that application since BO-071. The
            x64 rows `:15` and `:20`, which the entry of 3525 above quotes as
            `no-kernel-entry-path`, read `kernel-composition-unbuildable` since
            4862 (section 34).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "13352-13359")

        DocMarkdown(#"""
        §6.2 rule 2 and §6.5 rule 1, wording (TW-046, corrected here): the
            section used "boot configuration" for two objects, the signed
            member of the boot set (§6.3, measured into PCR 9 by §6.4 rule 1)
            and what the protected firmware variable holds (§6.5 rule 1), and
            §6.2 rule 2 had `tarboot` read "the boot configuration" before it
            selects the slot whose boot set holds one. The second object is now
            "the slot state". `tarboot` has always had two:
            `BootConfiguration` (`tarboot/Sources/Tarboot/BootConfiguration.swift:10`,
            BO-010) and `ProtectedSlotConfiguration` behind `ProtectedSlotStore`
            (`tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift:37`,
            BO-012).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "13360-13370")

        DocMarkdown(#"""
        §6.2 rule 2, the order ("reads the slot state, selects a slot,
            loads ..., verifies ..., measures ..., applies kernel address
            randomization, exits boot services, and jumps"):
            `enterMeasuredKernelOnUEFI`
            (`tarboot/Sources/Tarboot/UEFIKernelBoot.swift:228`) runs them in
            that order: `selectProtectedBootSlot` (`:295`), the read of the
            pair (`:300`), `prepareMeasuredKernelBoot` (`:332`: authentication,
            then the configuration's slot and floor, then `measure`, then
            `reserveKernel` at a drawn position), `firmware.finish` (`:415`),
            `enterKernel` (`:446`). A set that is refused is not measured.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "13371-13380")

        DocMarkdown(#"""
        §6.2 rule 3 ("when a key combination, a failed-boot counter or a
            recovery request selects it"). UEFI: all three
            (`UEFIKernelBoot.swift:293`, Ctrl-R, BO-016; `chooseSlot`,
            `tarwin-boot/Sources/TarwinBoot/Slots.swift:23`, which returns
            recovery when neither slot has an attempt left; the request byte of
            the slot state, BO-036). The raw payload: counter and request
            the same way, and the key combination as the chain's
            `tarwin,recovery-key` declaration (BO-078, `SoCChainEvidence.swift`,
            `tarboot/soc/Boot.swift`), each exercised by `soc/qemu/slots.sh`.
            **Gap:** the payload reads no input itself, and no chain for a
            real device exists that reads its keys and makes the declaration;
            the QEMU harness makes it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "13381-13392")

        DocMarkdown(#"""
        §6.3 ("kernel options allowed by the image's signature"; Appendix
            A.1 offset 200, "only options the boot set's signature allows").
            The parser takes the allowance as two arguments, a mask of options
            and a function from a flag's spelling to its bit
            (`parseBootConfiguration`, `BootConfiguration.swift:102`), and
            refuses a configuration that asks for anything outside them. The
            allowance is a function of the signer class the boot set's
            signature verified under (`bootFlagBit`, `allowedBootKernelOptions`,
            `tarboot/Sources/Tarboot/BootSecurityState.swift`, BO-077): the
            three UEFI applications and the raw payload pass it the class their
            `archiveSignature` just established. This train defines the flag
            `debug`, for the release key and the user-enrolled platform key,
            and no option bit, so the block's command options are zero and a
            configuration naming an option is refused (host tests
            `soCKernelBootRefusesFlagsAndOptionsTheSignatureDoesNotAllow`; on
            QEMU `soc/qemu/boot.sh` boots a `debug` set). The update service's
            authority still passes "no flags" (UP-029), so it refuses to
            install a debug set.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "13393-13410")

        DocMarkdown(#"""
        §6.3 ("canonical JSON"): closed, ordered and byte-exact (BO-010).
            The member also carries `securityVersion`, which is where §6.5
            rule 3's "each boot set carries a security version" is kept; §6.3's
            parenthesis lists slot, flags and kernel options and not it. Not a
            contradiction: the parenthesis is not said to be complete.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "13411-13415")

        DocMarkdown(#"""
        §6.5 rule 1 ("in a protected firmware variable (or the SoC's
            equivalent)"): on every path, UEFI included, the slot state is a
            16-byte TPM NV index (BO-012; `tarboot/Sources/Tarboot/FirmwareProtectedSlot.swift:4`
            under firmware, `0x01505401` over the TIS FIFO on a SoC chain,
            BO-054), not a UEFI variable. BO-012 reads the clause as naming no
            encoding. See open question 34.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "13416-13421")

        DocMarkdown(#"""
        §6.5 rule 2 ("`tarboot` decrements the counter before booting an
            unconfirmed slot ... A slot whose counter reaches zero is abandoned
            and the other slot is booted"): `chooseSlot` (`Slots.swift:23`)
            read case by case: an unconfirmed slot with tries left boots with
            one fewer, persisted before the boot (`selectProtectedBootSlot`
            writes and reads back); with none left the other slot is taken if
            it is confirmed or has tries; with neither, recovery; a stored
            count above 3 or an active slot above 1 selects recovery. A
            confirmed slot is never charged. `confirmRuntimeBootSuccess` still
            has no caller outside tests and the conformance guest
            (`conformance/guest/Sources/GuestCases/BootAndUpdate.swift:114`,
            which confirms over a store of its own).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "13422-13433")

        DocMarkdown(#"""
        §6.5 rule 4: the entry above ("no image contains a program that
            calls `reinstallSlot`") is superseded by section 30's:
            `TarwinPanicRecovery.reinstallSlot`
            (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Slots.swift:157`)
            and `recoverSlots` (both slots, PN-050) call it under
            `RecoveryProgram` (PN-053). What stands is section 30's gap: no
            recovery boot set is built that runs that program.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "13434-13440")

        DocMarkdown(#"""
        §6.6, the paragraph on the block (corrected here to agree with
            Appendix A.1): it had "the UEFI runtime services table" where A.1
            offset 48 is the "UEFI system table physical address", listed three
            of the five security bits of offset 176, and did not name the
            physical base, the command options or the panic record of offsets
            192, 200 and 208. `tarboot` writes the system table's address
            (`UEFIKernelBoot.swift:274`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "13441-13447")

        DocMarkdown(#"""
        §6.6, who writes the security state (A.1 offset 176; BO-077):
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "13448-13448")

        DocMarkdown(#"""
        bit 0 (Secure Boot): the UEFI composition sets it after its
              firmware admission (`UEFIKernelBoot.swift`); the raw payload
              from the chain's declaration (`tarboot/soc/Boot.swift`).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "13449-13451")

        DocMarkdown(#"""
        bit 1 (debug image): the `debug` flag of the signed boot
              configuration (`bootInfoForMeasuredKernel`, `KernelPlacement.swift`).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "13452-13453")

        DocMarkdown(#"""
        bit 2 (developer mode): byte 11 of the protected slot object,
              read before selection on both paths (`UEFIKernelBoot.swift`,
              `soc/Boot.swift`), or on the raw payload the chain's declaration;
              measured into PCR 9 behind the boot configuration
              (`measureSoCBootSet`, `FirmwareBootServices.measureBootSet`).
              `setProtectedDeveloperMode` (`tarwin-boot`) is the write; **gap:**
              nothing in the running system calls it yet. The recovery
              program rebuilds an unreadable slot object with the mode off
              (`tarwin-panic/recovery`, `Slots.swift`).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "13454-13462")

        DocMarkdown(#"""
        bit 3 (standard installation): the boot set verified under the
              user-enrolled platform key (`bootIsStandardInstallation`).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "13463-13464")

        DocMarkdown(#"""
        Host tests `soCKernelBootReportsDebugImageAndStandardInstallationFromWhatWasSigned`,
        `soCMeasurementInDeveloperModeExtendsPCR9OnceMore`,
        `developerModeIsStoredOnceAndSurvivesEveryBootTransition`; on QEMU
        `soc/qemu/boot.sh` boots a `debug` set on a chain in developer mode
        and the test kernel finds state 7 and the measurement;
        `uefi/qemu/boot.sh` sets the object's byte and requires state 5,
        the measurement, and the byte still set after the boot. Both
        scripts end with a boot whose machine holds the set's root as the
        root its owner enrolled and no release root (`TARBOOT_ROOT=platform`
        of the two `run.sh`: `tarwin,platform-root` from the chain, the
        platform root built into the application) and require state 9.
        """#)
            .docAttribute("audit-continuation-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "13465-13475")

        DocMarkdown(#"""
        bit 4 (soft reboot): `tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:171`.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "13476-13476")

        DocMarkdown(#"""
        §25.5 rule 3 ("Developer mode and debug images are measured and
        appear in attestations") and §4.2 ("early console (UART or firmware
        framebuffer, debug images only)") depend on bits 1 and 2; the attestation statement takes them
        as arguments (section 25) that nothing fills from the block.
        """#)
            .docAttribute("audit-continuation-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "13477-13480")

        DocMarkdown(#"""
        §6.6 ("the address of the previous kernel's panic record, if there
            is one"; A.1 offset 208 and map type 9; §28.4 rule 2, "a reserved
            RAM region preserved across warm reset"; BO-081). `tarboot` now
            gives the region and states the record. The raw payload takes the
            region the chain declares, the `/reserved-memory` child compatible
            with `tarwin,panic-record` (`socPanicRecordRegion`,
            `tarboot/Sources/Tarboot/PanicRecordRegion.swift`), types exactly
            those pages 9 (`writeSoCMemoryMap`) and stops on a declaration it
            cannot use (`tarboot/soc/Boot.swift`). The UEFI application keeps
            1 MiB itself and intends to keep the same pages at every boot through
            a boot-services-only variable (`FirmwareBootServices.reservePanicRecord`,
            `FirmwareExit.swift`). At 17198 the implementation centralized the
            attributes as numeric 6, which under UEFI is boot-services plus runtime
            access and lacks non-volatile rather than the required non-volatile
            boot-services form 3. Until tarboot is corrected this is negative
            evidence for the warm-reset variable, not proof of it.
            Offset 208 is the region's address when its first byte is the
            commit byte, else zero. Host tests
            `soCPanicRecordRegionIsTheOneTheChainDeclares`,
            `soCMemoryMapGivesThePanicRecordRegionItsOwnType`,
            `measuredKernelHandoffNamesThePanicRecordRegionAndThePreviousRecord`,
            `uefiPanicRecordRegionIsRememberedOrPlacedInTheLargestFreeExtent`;
            on QEMU `soc/qemu/boot.sh` has the test kernel commit a record and
            reset, and requires the next boot to be handed it intact, and
            `uefi/qemu/boot.sh` requires the same region on a boot that
            continues with the previous one's variables, then has the test
            kernel commit a record and reset through PSCI (asked for by a file
            in QEMU's firmware configuration, there being no tree to say it
            in) and requires the boot firmware starts next to be handed the
            record intact in the same pages. **Gap:** the firmware's
            persistent error store of §28.4 rule 2 is not `tarboot`'s to fill.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "13481-13511")

        DocMarkdown(#"""
        §6.6, who reads the block. The linked kernel reads the train, the
            eight entropy words, the two kernel bases, the memory map, the
            device tree and the boot set's extent
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:40`,
            `:50`, `:77`, `:107`; `DeviceMemory.swift:49`; `MemoryStage.swift:152`).
            **Gap:** it reads none of the RSDP, the UEFI system table, the
            framebuffer, the event log, the slot, the security state, the
            command options or the panic record address: nothing in it
            behaves differently in recovery, on a debug image, in developer
            mode or after a soft reboot, and the log it would extend (§6.4
            rule 2) is not opened.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "13512-13522")

        DocMarkdown(#"""
        §6.6 ("the framebuffer description (for the early console on debug
            images and the boot splash)"): `tarboot` fills the description
            on both paths (decision BO-082): from the current graphics output
            mode on UEFI (`tarboot/Sources/Tarboot/FirmwareDisplay.swift`,
            its two linear formats and a bit-mask format with their masks),
            and on the raw payload from the `simple-framebuffer` node the
            chain declares (`socFramebuffer`,
            `tarboot/Sources/Tarboot/SoCFramebuffer.swift`), described only
            when the memory map keeps the aperture out of usable memory
            (`tarboot/soc/Boot.swift`). `tarwin-boot` reads it back with
            `describedFramebuffer` (`DebugConsole.swift`). On QEMU `virt`
            `tarboot/soc/qemu/boot.sh` has the test kernel require the
            declared mode and draw to it, and a declaration in usable memory
            describe none; the aarch64 UEFI machine has a `ramfb` display
            (`tarboot/uefi/qemu/run.sh`) and `uefi/qemu/boot.sh` requires the
            same of firmware's graphics output mode. The x64 and rv64 UEFI
            machines have no display. Firmware takes the `ramfb` memory from
            RAM as `EfiReservedMemoryType`, which no count of the map's
            memory can include, so installed memory for §5.2 is what the
            SMBIOS memory devices state and never less than the map
            describes (decision BO-083, `firmwareInstalledMemoryBytes`,
            `tarboot/Sources/Tarboot/FirmwareMemoryDevices.swift`); the
            aarch64 run is a machine of exactly 16 GiB. **Gap:** no source of `tarwin/` or `tessera/build/` draws a
            boot splash (no match for "splash" outside this file), and the
            framebuffer console (`tarwin-boot/Sources/TarwinBoot/DebugConsole.swift:31`)
            is constructed only by `tessera/build/tarwin-stage0/Kernel/Entry.swift:71`,
            with `debugImage: true` written as a literal.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "13523-13549")

        DocMarkdown(#"""
        §6.6, entry state, aarch64 ("data and instruction caches clean to
            the point of coherency for the loaded images"): both aarch64
            loaders clean the loaded range by `dc cvac` and invalidate by
            `ic ivau` before the transfer (`tarboot/soc/aarch64/Entry.S:186`,
            `:195`; `tarboot/uefi/aarch64/Entry.S:139`, `:148`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "13550-13554")

        DocMarkdown(#"""
        §6.7 ("PAN, BTI, PAC keys, CET, Zicfiss and Zicfilp, SMEP, SMAP,
            UMIP"), the boot processor: x64 sets SMEP, SMAP, UMIP and CET in
            `CR4` where CPUID enumerates each, and `IA32_S_CET`, before its
            first call (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:564`
            to `:618`); aarch64 sets PAN at `:135` and the keys and the
            `SCTLR_EL2` enables at `:232` to `:250` of its `Entry.S`. The gap
            of 2645 stands: no composition starts a secondary processor
            (`ArchAarch64.swift:351`; the x64 and rv64 compositions name no
            start call).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "13555-13563")

        DocMarkdown(#"""
        Folded at 9032 (AH-065, the change of 8736; read), §6.6 (the entry state,
          "all other CPUs held by PSCI" on aarch64) and §6.7 ("Secondary CPUs
          start through PSCI `CPU_ON` (aarch64), INIT-SIPI-SIPI or the ACPI
          multiprocessor wakeup mailbox (x64), or SBI HSM `hart_start`
          (rv64)"). The hosted machine's `start(cpu:)` put a CPU online
          at once and could not fail. `HostedMachine.installStartFirmware`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/CPUStart.swift:91`)
          gives it a firmware with the shape the three calls share:
          `declareSecondaryEntry(at:)` (`:124`), `startCPU(_:entry:context:)`
          (`:140`), which returns before the CPU runs and can answer
          `alreadyOn`, `onPending`, `invalidAddress`, `denied` or
          `internalFailure`, and `cpuPowerState` (`:241`). The CPU arrives one
          latency later on the machine counter in the bare entry state
          (interrupts masked, no per-CPU base), so §6.7's
          "Each CPU enables its security features ... before it runs any other
          kernel code" can be observed; a start can be refused or never delivered
          (`setCPUStartFault`), and `enterKernel` refuses a soft reboot while
          a CPU is pending.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "13565-13582")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-065: no `CPU_OFF` (a CPU
            goes off by returning from its entry), and an entry must be an
            address the kernel declared. Neither contradicts §6.7.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "13583-13585")

        DocMarkdown(#"""
        **Gap that stands.** No source outside `tarwin-arch-hosted` calls
            `installStartFirmware`, `startCPU` or `declareSecondaryEntry`
            (searched every package and `tessera/build`): no hosted kernel
            brings its secondary CPUs up through it, and the linked kernel
            still starts none (`composedProcessorCount` is 1). It changes no
            status. The change also restored the row AH-061, lost at 8015
            (section 38).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "13586-13592")

        DocMarkdown(#"""
        Folded at 9247 (AH-067, the change of 9058; read), §4.2 ("early
          console (UART or firmware framebuffer, debug images only)"), §6.6
          ("the framebuffer description (for the early console on debug images
          and the boot splash)") and Appendix A.1 (offset 56, "Framebuffer:
          `u64` base, `u32` width, `u32` height, `u32` stride, `u32` format").
          The hosted machine had no display. `HostedFramebuffer`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareFramebuffer.swift:129`)
          is one: 32-bit pixels in a mode the firmware chose
          (`HostedFramebufferMode`, `:40`), no registers, an aperture mapped
          like device memory (`mapFramebuffer`, `:310`), and a description
          with the five fields of A.1 (`bootDescription`, `:211`;
          `framebufferDescription`, `:298`). The display is the platform's,
          not a machine's (`framebufferSlot`, `Reset.swift:64`): a soft reboot
          leaves what is shown and describes the same aperture to the next
          kernel, a reset sets the mode again (`platformReset`, `Reset.swift:171`),
          and after a display driver takes the controller (`takeDisplay`,
          `:221`) no framebuffer is described.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "13593-13609")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-067: the stride counts
            pixels and may exceed the width; the format values are those of
            the UEFI graphics output protocol's two linear formats (0 red in
            the low byte, 1 blue); a base of zero means no framebuffer; a
            kernel entered by soft reboot after a driver took the display is
            described none. A.1 gives the fields and none of these meanings.
            The row says this is what `tarwin-boot`'s `DebugFramebufferMode`
            reads; no source has a type of that name, and the one that reads
            the stride and format this way is `DisplayMode`
            (`tarwin-boot/Sources/TarwinBoot/DebugConsole.swift:2`).
            No contradiction was found; no text was changed. The stride's
            unit and the format's values are part of the handoff between
            `tarboot` and the kernel, so they are open question 42.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "13610-13622")

        DocMarkdown(#"""
        **Gap that stands.** No source outside `tarwin-arch-hosted` names
            `HostedFramebuffer`, `mapFramebuffer` or `takeDisplay` (searched
            the sources and scripts of every package and of `tessera/build`):
            no hosted kernel draws an early console or a boot splash into it,
            and the linked kernel's early console is still the UART alone.
            Host evidence only (`FirmwareFramebufferTests.swift`, 10 tests).
            It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "13623-13629")

        DocMarkdown(#"""
        Folded at 9247 (PN-059, the change of 9244; read, not run), §6.5
          rule 4 ("A recovery boot set lives in its own partition, signed with
          the same chain, and can reinstall both slots") and §6.6. A recovery
          boot set is now built: `tarwin-panic/recovery/RecoveryBootSet` links
          the recovery program as a kernel image (`build.sh`, `kernel.ld`),
          and `run.sh` has `tarboot`'s own tools sign it and pack it as the
          kernel of `BOOT-RECOVERY` (`run.sh:83`), then starts `tarboot`'s SoC
          payload on QEMU's aarch64 `virt` with a TPM. `Kernel.swift` decodes
          the boot information block with `TarwinBoot`, refuses a producer
          outside its train window, and serves only when the block's slot is
          recovery (`Kernel.swift:37`). This supersedes "no recovery boot set
          is built" in this section's entries above (the reinstallation entry
          and the `recoverSlots` entry) for aarch64. The rest is section 30's
          entry of the same sequence.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "13630-13643")

        DocMarkdown(#"""
        **Gaps that stand** (stated by `tarwin-panic/README.md:380` to
            `:392` and confirmed in the sources): the set is loaded from
            memory the harness filled, not from "its own partition"; there is
            no rv64 or x64 entry (`RecoveryBootSet/` has an `aarch64` folder
            only, and `run.sh:40` accepts no other architecture); `tarboot`
            hands over no panic record address on that path.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "13644-13649")

        DocMarkdown(#"""
        Read at 9418: the entry above on the panic record region and TBIB
          offset 208 (BO-081; written by the change of 9340) was compared with
          its sources (`socPanicRecordRegion`, `reservePanicRecord` and the
          four host tests it names exist as cited) and stands. `soc/qemu/boot.sh`
          was not run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "13650-13654")

        DocMarkdown(#"""
        Folded at 11326 (BO-086, the change of 11298; read, the UEFI scripts
          not run). §6.2's UEFI order is now observable at the last point where
          tarboot still has firmware's console: `enterMeasuredKernelOnUEFI`
          takes `kernelInstalled` and calls it after `prepareMeasuredKernelBoot`
          has authenticated, measured and installed the relocated kernel, before
          the handoff allocations and `ExitBootServices`
          (`tarboot/Sources/Tarboot/UEFIKernelBoot.swift:414` to `:434`). The
          aarch64, x64 and rv64 applications write the fixed line "tarboot:
          kernel measured and installed"; `uefi/qemu/run.sh` inspects the machine
          only after that line, and `uefi/qemu/tarwin.sh` requires it of both
          randomized boots. This is evidence plumbing, not a new boot step: the
          line does not claim that firmware exit or kernel entry succeeded, and
          the harness still requires the kernel's own stage word. No gap of §6
          is closed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "13656-13669")

        DocMarkdown(#"""
        Folded at 12537 (QE-018 and QE-019, the changes of 12451 and 12500;
          read, the harness not run), §6.2 with §34's end-to-end boot evidence.
          The x64 `tarboot-uefi` control now boots QEMU's stock
          `edk2-x86_64-code.fd`, while only the `secure-uefi` chain uses
          `edk2-x86_64-secure-code.fd` (`conformance/e2e/run.sh:546` to `:549`,
          `:733` to `:737`), so the control no longer measures the wrong
          firmware path. Every end-to-end boot path first requires QEMU 8.1 or
          later and refuses an older or unparseable emulator as a harness
          environment error (`conformance/e2e/toolchain.sh:22` to `:30`), rather
          than recording a missing emulated feature as Tarwin's boundary. This
          machine has QEMU 6.2, so no boot was run here and every boot-chain gap
          stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "13671-13682")

        DocMarkdown(#"""
        Folded at 12609 (the change of 12605; read, the scenario not run),
          §6.3's rule that a boot set is valid only in the slot its signed
          configuration names. `conformance/e2e/slot-scenarios.sh` now reuses
          the correctly signed B set as slot A, then requires exactly three
          wrong-slot refusals, one `TARWIN-B0003` fallback, a passing kernel
          entered from slot B and the offline protected state
          `active=B a=0- b=2- recovery=0 floor=1` (`:103` to `:176`). It checks
          both the SoC chain's explicit mismatch line and the UEFI chain's
          generic authenticated-set refusal, while rejecting a signature or
          rollback diagnostic as evidence that the scenario measured the wrong
          refusal. This is the first end-to-end slot-binding oracle the audit
          has found, and it narrows the boot-chain evidence gap. **Gaps:** it
          was not run here (the harness now requires QEMU 8.1 while this machine
          has 6.2); it remains harness evidence for tarboot and the recovery
          chain, not proof that the linked kernel itself implements recovery.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "13684-13698")

        DocMarkdown(#"""
        Folded at 13138 (the change of 13138; read, not run), evidence for the
          Secure Boot chain of §6.1 and §6.2 rather than new boot behavior.
          `tarboot/uefi/qemu/secure-boot-vars.sh:24` to `:43` builds a fresh
          disposable EDK II variable store, key and certificate from an enforcing
          aarch64 Secure Boot template and refuses a template whose Secure Boot is
          off; `boot.sh:25` to `:36` consumes those pieces and `:58` to `:64`
          checks the security state reported for a release boot set. This makes
          the existing enforcing-Secure-Boot QEMU evidence reproducible without a
          machine-specific manual store. It is harness evidence only: tarboot's
          admission code did not change, the script was not run here, and no new
          target boot resulted. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "89")
            .docAttribute("audit-node-source-lines", "13700-13710")

        DocMarkdown(#"""
        Folded at 15123 (the change of 14656; read, the boot chain not run),
          §6.1/§6.2 Secure-Boot chain evidence. `TarbootConsole` now treats the
          platform stand-in's report as separate harness evidence and rejects a
          `secure-uefi` evaluation in which tarboot started without that report,
          because identical tarboot lines otherwise cannot distinguish the
          measured chain from firmware starting tarboot directly
          (`conformance/e2e/Sources/BootChainEvidence/TarbootConsole.swift:99`
          to `:117`; enforced in
          `Sources/tarwin-boot-e2e/main.swift:301` to `:309`). The rv64 chain is
          explicit harness truth: QEMU ships no enforcing RISC-V EDK II here, so
          `SECURE_FIRMWARE_RV64` and its variable-store template must be
          supplied or the chain is recorded as not started
          (`conformance/e2e/run.sh:521` to `:530`, `:555` to `:579`). **Gaps:**
          this sharpens evidence collection but boots nothing by itself; no
          rv64 Secure-Boot firmware was present in this workspace, the recorded
          boundary remains composition-unbuildable, and the boot-set/target gaps
          of section 6 stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "90")
            .docAttribute("audit-node-source-lines", "13712-13728")
    }
}
