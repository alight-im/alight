import DocKit

/// Root index of the Tarwin DocKit documentation tree and the ledger of the
/// markdown-to-DocKit conversion itself.
///
/// Every page under `tessera-packages/tarwin/documentation` is a `@DocPage`
/// Swift file, one file per page, sharded into one folder per subsystem so
/// parallel lanes produce disjoint Cairn merges. The strict DocKit pipeline
/// has rendered this tree end-to-end, so the render gate no longer blocks
/// retirement of the original markdown; deletion is still a separate
/// tree-wide migration across package ownership boundaries. Until that
/// migration this index is the conversion-coverage tracker: each source
/// document is listed here with its conversion state, and the lane keeps
/// this ledger current in the same request as every conversion.
@DocPage(title: "Tarwin documentation", path: "tarwin")
enum TarwinDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        This directory is the documentation lane's canonical index for the Tarwin
        implementation. It separates three kinds of material that are easy to confuse:

        - [coverage.md](coverage.md) — the requirement-by-requirement evidence ledger.
          It records what exists, what the evidence does not prove and what remains
          before a requirement can be called implemented.
        - [decisions.md](decisions.md) — the implementation decision ledger. Entries
          record the exact mechanism chosen where the specification leaves a design
          choice, together with the reason and the tests that pin it.
        - [spec-audit.md](spec-audit.md) — the rolling audit of landed implementation
          evidence against the specification. It is a historical and current-state
          audit trail, not an operator guide.
        - [validation.md](validation.md) — the operator guide for repeating boot,
          hosted user-mode, macOS integration, conformance and release-packaging
          validation without mistaking one evidence class for another.

        Package-owned specifications and wire formats remain beside their packages.
        In particular, the end-to-end boot harness owns
        [../conformance/e2e/README.md](../conformance/e2e/README.md) and the generated
        boundary ledger
        [../conformance/e2e/boundaries.tsv](../conformance/e2e/boundaries.tsv); release
        packaging owns [../packaging/README.md](../packaging/README.md). This index
        links those documents rather than copying their detailed contracts.
        """#)

        DocText("Status discipline").docHeading(1).tocID("status-discipline")

        DocMarkdown(#"""
        Tarwin is still release-blocked. Hosted user-mode execution on macOS is real
        development evidence, but it is not native hardware acceptance and not a
        substitute for the reference-ISA conformance and performance gates. QEMU boots
        that stop at a recorded implementation boundary are evidence of the current
        boundary, not evidence that the rest of the chain works. A tool or emulator
        missing from a host produces missing harness evidence, not a passing result.

        When implementation behavior or validation harnesses change, update the
        relevant package document and the appropriate ledger in this directory in the
        same request. Do not edit `conformance/e2e/boundaries.tsv` by hand; it is
        rewritten only by the boot harness's recording mode when a boot boundary has
        actually moved.
        """#)

        DocText(#"""
        Conversion note: the source index above is contiguous and exactly as written. In this DocKit tree the linked end-to-end boot validation and release-packaging contracts are additionally represented by the full-fidelity pages listed below; `boundaries.tsv` remains generated harness data rather than documentation content.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        This catalogue is the central integration point for Tarwin DocKit pages landed in the shared documentation tree. It is grouped by shard so subsystem lanes can land independently without the index losing a page. Decision rows are represented by their additive shard structure because a row-by-row copy would duplicate the multi-thousand-row decision ledger rather than add navigation.
        """#)

        DocText(#"""
        Catalogue completeness at this ledger revision: all 379 other non-decision DocKit page files under `tessera-packages/tarwin/documentation` are named below, as are the three root decision-ledger pages and the 49 additive decision shard gateway pages. The additive decision inventory matches the tree exactly at those 49 prefix shards carrying 3,100 row pages. A newly landed page is integrated only when its exact `@DocPage` title, DocKit path and file path appear here or, for a decision row, when its prefix shard count moves in the same request. Catalogue presence is navigation rather than conversion proof: a subsystem page does not move its markdown source out of the unreconciled inventory unless the conversion ledger records the exact full-fidelity correspondence.
        """#)

        DocText("Coverage ledger").docHeading(2).tocID("catalogue-coverage")

        DocText(#"""
        Tarwin 26.11.1 coverage (`tarwin/coverage`) — `coverage/CoverageLedger.swift`.
        """#)

        DocText(#"""
        Tarwin coverage conversion integrity (`tarwin/coverage/conversion-integrity`) — `coverage/ConversionIntegrity.swift`.
        """#)

        DocText(#"""
        Tarwin coverage source fidelity audit (`tarwin/coverage/source-fidelity-audit`) — `coverage/SourceFidelityAudit.swift`.
        """#)

        DocText(#"""
        Tarwin evidence, open gates and test repetition (`tarwin/coverage/evidence-open-gates`) — `coverage/EvidenceAndOpenGates.swift`.
        """#)

        DocText(#"""
        Tarwin coverage evidence classes (`tarwin/coverage/evidence-classes`) — `coverage/EvidenceClasses.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17489–17542 (`tarwin/coverage/sequences-17489-17542`) — `coverage/Sequence17489To17542.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17543–17592 (`tarwin/coverage/sequences-17543-17592`) — `coverage/Sequence17543To17592.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17593–17644 (`tarwin/coverage/sequences-17593-17644`) — `coverage/Sequence17593To17644.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17645–17696 (`tarwin/coverage/sequences-17645-17696`) — `coverage/Sequence17645To17696.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17697–17815 (`tarwin/coverage/sequences-17697-17815`) — `coverage/Sequence17697To17815.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17816–17836 (`tarwin/coverage/sequences-17816-17836`) — `coverage/Sequence17816To17836.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17837–17864 (`tarwin/coverage/sequences-17837-17864`) — `coverage/Sequence17837To17864.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17865–17879 (`tarwin/coverage/sequences-17865-17879`) — `coverage/Sequence17865To17879.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17880–17899 (`tarwin/coverage/sequences-17880-17899`) — `coverage/Sequence17880To17899.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17900–17942 (`tarwin/coverage/sequences-17900-17942`) — `coverage/Sequence17900To17942.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17943–17965 (`tarwin/coverage/sequences-17943-17965`) — `coverage/Sequence17943To17965.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17966–17985 (`tarwin/coverage/sequences-17966-17985`) — `coverage/Sequence17966To17985.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 17986–18014 (`tarwin/coverage/sequences-17986-18014`) — `coverage/Sequence17986To18014.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18015–18031 (`tarwin/coverage/sequences-18015-18031`) — `coverage/Sequence18015To18031.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18032–18101 (`tarwin/coverage/sequences-18032-18101`) — `coverage/Sequence18032To18101.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18102–18264 (`tarwin/coverage/sequences-18102-18264`) — `coverage/Sequence18102To18264.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18265–18292 (`tarwin/coverage/sequences-18265-18292`) — `coverage/Sequence18265To18292.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18293–18364 (`tarwin/coverage/sequences-18293-18364`) — `coverage/Sequence18293To18364.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18365–18471 (`tarwin/coverage/sequences-18365-18471`) — `coverage/Sequence18365To18471.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18472–18486 (`tarwin/coverage/sequences-18472-18486`) — `coverage/Sequence18472To18486.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18487–18509 (`tarwin/coverage/sequences-18487-18509`) — `coverage/Sequence18487To18509.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18510–18539 (`tarwin/coverage/sequences-18510-18539`) — `coverage/Sequence18510To18539.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18540–18572 (`tarwin/coverage/sequences-18540-18572`) — `coverage/Sequence18540To18572.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18573–18648 (`tarwin/coverage/sequences-18573-18648`) — `coverage/Sequence18573To18648.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18649–18715 (`tarwin/coverage/sequences-18649-18715`) — `coverage/Sequence18649To18715.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18716–18788 (`tarwin/coverage/sequences-18716-18788`) — `coverage/Sequence18716To18788.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18789–18819 (`tarwin/coverage/sequences-18789-18819`) — `coverage/Sequence18789To18819.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18820–18862 (`tarwin/coverage/sequences-18820-18862`) — `coverage/Sequence18820To18862.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18863–18946 (`tarwin/coverage/sequences-18863-18946`) — `coverage/Sequence18863To18946.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18947–18995 (`tarwin/coverage/sequences-18947-18995`) — `coverage/Sequence18947To18995.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 18996–19021 (`tarwin/coverage/sequences-18996-19021`) — `coverage/Sequence18996To19021.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 19022–19034 (`tarwin/coverage/sequences-19022-19034`) — `coverage/Sequence19022To19034.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 19035–19052 (`tarwin/coverage/sequences-19035-19052`) — `coverage/Sequence19035To19052.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 19053–19104 (`tarwin/coverage/sequences-19053-19104`) — `coverage/Sequence19053To19104.swift`.
        """#)

        DocText(#"""
        Tarwin coverage sequences 19105–19160 (`tarwin/coverage/sequences-19105-19160`) — `coverage/Sequence19105To19160.swift`.
        """#)

        DocText("Implementation decision ledgers").docHeading(2).tocID("catalogue-decisions")

        DocText(#"""
        Tarwin implementation decision ledger (`tarwin/decisions/ledger`) — `decisions/TarwinImplementationDecisionLedger.swift`.
        """#)

        DocText(#"""
        Tessera implementation decision log (`tarwin/decisions/tessera-log`) — `decisions/TesseraImplementationDecisionLog.swift`.
        """#)

        DocText(#"""
        Decision ledger conversion integrity (`tarwin/decisions/conversion-integrity`) — `decisions/DecisionsConversionIntegrity.swift`.
        """#)

        DocText("Additive decision shard gateways").docHeading(3).tocID("catalogue-decision-shard-gateways")

        DocText(#"""
        AA decision shard (`tarwin/decisions/shards/aa`) — `decisions/DecisionShardAA.swift`.
        AC decision shard (`tarwin/decisions/shards/ac`) — `decisions/DecisionShardAC.swift`.
        AH decision shard (`tarwin/decisions/shards/ah`) — `decisions/DecisionShardAH.swift`.
        AR decision shard (`tarwin/decisions/shards/ar`) — `decisions/DecisionShardAR.swift`.
        AX decision shard (`tarwin/decisions/shards/ax`) — `decisions/DecisionShardAX.swift`.
        BO decision shard (`tarwin/decisions/shards/bo`) — `decisions/DecisionShardBO.swift`.
        BR decision shard (`tarwin/decisions/shards/br`) — `decisions/DecisionShardBR.swift`.
        DG decision shard (`tarwin/decisions/shards/dg`) — `decisions/DecisionShardDG.swift`.
        DV decision shard (`tarwin/decisions/shards/dv`) — `decisions/DecisionShardDV.swift`.
        E2E decision shard (`tarwin/decisions/shards/e2e`) — `decisions/DecisionShardE2E.swift`.
        EN decision shard (`tarwin/decisions/shards/en`) — `decisions/DecisionShardEN.swift`.
        EV decision shard (`tarwin/decisions/shards/ev`) — `decisions/DecisionShardEV.swift`.
        EX decision shard (`tarwin/decisions/shards/ex`) — `decisions/DecisionShardEX.swift`.
        FZ decision shard (`tarwin/decisions/shards/fz`) — `decisions/DecisionShardFZ.swift`.
        GP decision shard (`tarwin/decisions/shards/gp`) — `decisions/DecisionShardGP.swift`.
        HK decision shard (`tarwin/decisions/shards/hk`) — `decisions/DecisionShardHK.swift`.
        HS decision shard (`tarwin/decisions/shards/hs`) — `decisions/DecisionShardHS.swift`.
        HV decision shard (`tarwin/decisions/shards/hv`) — `decisions/DecisionShardHV.swift`.
        IM decision shard (`tarwin/decisions/shards/im`) — `decisions/DecisionShardIM.swift`.
        IP decision shard (`tarwin/decisions/shards/ip`) — `decisions/DecisionShardIP.swift`.
        JT decision shard (`tarwin/decisions/shards/jt`) — `decisions/DecisionShardJT.swift`.
        KC decision shard (`tarwin/decisions/shards/kc`) — `decisions/DecisionShardKC.swift`.
        LD decision shard (`tarwin/decisions/shards/ld`) — `decisions/DecisionShardLD.swift`.
        LT decision shard (`tarwin/decisions/shards/lt`) — `decisions/DecisionShardLT.swift`.
        MM decision shard (`tarwin/decisions/shards/mm`) — `decisions/DecisionShardMM.swift`.
        NET decision shard (`tarwin/decisions/shards/net`) — `decisions/DecisionShardNET.swift`.
        OB decision shard (`tarwin/decisions/shards/ob`) — `decisions/DecisionShardOB.swift`.
        OH decision shard (`tarwin/decisions/shards/oh`) — `decisions/DecisionShardOH.swift`.
        PD decision shard (`tarwin/decisions/shards/pd`) — `decisions/DecisionShardPD.swift`.
        PN decision shard (`tarwin/decisions/shards/pn`) — `decisions/DecisionShardPN.swift`.
        PO decision shard (`tarwin/decisions/shards/po`) — `decisions/DecisionShardPO.swift`.
        PR decision shard (`tarwin/decisions/shards/pr`) — `decisions/DecisionShardPR.swift`.
        PT decision shard (`tarwin/decisions/shards/pt`) — `decisions/DecisionShardPT.swift`.
        PW decision shard (`tarwin/decisions/shards/pw`) — `decisions/DecisionShardPW.swift`.
        QE decision shard (`tarwin/decisions/shards/qe`) — `decisions/DecisionShardQE.swift`.
        RC decision shard (`tarwin/decisions/shards/rc`) — `decisions/DecisionShardRC.swift`.
        RV decision shard (`tarwin/decisions/shards/rv`) — `decisions/DecisionShardRV.swift`.
        SE decision shard (`tarwin/decisions/shards/se`) — `decisions/DecisionShardSE.swift`.
        ST decision shard (`tarwin/decisions/shards/st`) — `decisions/DecisionShardST.swift`.
        SW decision shard (`tarwin/decisions/shards/sw`) — `decisions/DecisionShardSW.swift`.
        SY decision shard (`tarwin/decisions/shards/sy`) — `decisions/DecisionShardSY.swift`.
        TA decision shard (`tarwin/decisions/shards/ta`) — `decisions/DecisionShardTA.swift`.
        TCP decision shard (`tarwin/decisions/shards/tcp`) — `decisions/DecisionShardTCP.swift`.
        TH decision shard (`tarwin/decisions/shards/th`) — `decisions/DecisionShardTH.swift`.
        TJ decision shard (`tarwin/decisions/shards/tj`) — `decisions/DecisionShardTJ.swift`.
        TL decision shard (`tarwin/decisions/shards/tl`) — `decisions/DecisionShardTL.swift`.
        TS decision shard (`tarwin/decisions/shards/ts`) — `decisions/DecisionShardTS.swift`.
        UP decision shard (`tarwin/decisions/shards/up`) — `decisions/DecisionShardUP.swift`.
        VM decision shard (`tarwin/decisions/shards/vm`) — `decisions/DecisionShardVM.swift`.
        """#)

        DocText(#"""
        Additive row shards: `decisions/aa` (76 pages); `decisions/ac` (45 pages); `decisions/ah` (86 pages); `decisions/ar` (78 pages); `decisions/ax` (73 pages); `decisions/bo` (148 pages); `decisions/br` (1 page); `decisions/dg` (1 page); `decisions/dv` (162 pages); `decisions/e2e` (4 pages); `decisions/en` (2 pages); `decisions/ev` (1 page); `decisions/ex` (217 pages); `decisions/fz` (47 pages); `decisions/gp` (84 pages); `decisions/hk` (24 pages); `decisions/hs` (17 pages); `decisions/hv` (37 pages); `decisions/im` (59 pages); `decisions/ip` (101 pages); `decisions/jt` (7 pages); `decisions/kc` (28 pages); `decisions/ld` (156 pages); `decisions/lt` (69 pages); `decisions/mm` (242 pages); `decisions/net` (127 pages); `decisions/ob` (128 pages); `decisions/oh` (1 page); `decisions/pd` (134 pages); `decisions/pn` (73 pages); `decisions/po` (1 page); `decisions/pr` (62 pages); `decisions/pt` (3 pages); `decisions/pw` (151 pages); `decisions/qe` (21 pages); `decisions/rc` (28 pages); `decisions/rv` (5 pages); `decisions/se` (87 pages); `decisions/st` (87 pages); `decisions/sw` (1 page); `decisions/sy` (30 pages); `decisions/ta` (24 pages); `decisions/tcp` (1 page); `decisions/th` (5 pages); `decisions/tj` (9 pages); `decisions/tl` (5 pages); `decisions/ts` (194 pages); `decisions/up` (79 pages); `decisions/vm` (79 pages).
        """#)

        DocText("Specification audit — foundation sections").docHeading(2).tocID("catalogue-spec-audit-foundation")

        DocText(#"""
        Tarwin specification audit — foundation (`tarwin/spec-audit/foundation`) — `spec-audit/foundation/FoundationSpecAuditIndex.swift`.
        """#)

        DocText(#"""
        Tarwin foundation specification audit verification (`tarwin/spec-audit/foundation/conversion-verification`) — `spec-audit/foundation/FoundationSpecAuditConversionVerification.swift`.
        """#)

        DocText(#"""
        §1 Status, scope and rules for implementers — Partial (`tarwin/spec-audit/foundation/01-status-scope-and-rules`) — `spec-audit/foundation/SpecAudit01StatusScopeAndRules.swift`.
        """#)

        DocText(#"""
        §2 Terminology — Informative (`tarwin/spec-audit/foundation/02-terminology`) — `spec-audit/foundation/SpecAudit02Terminology.swift`.
        """#)

        DocText(#"""
        §3 Goals, non-goals and related work — Informative (`tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work`) — `spec-audit/foundation/SpecAudit03GoalsNonGoalsAndRelatedWork.swift`.
        """#)

        DocText(#"""
        §4 Architecture — Mechanism (`tarwin/spec-audit/foundation/04-architecture`) — `spec-audit/foundation/SpecAudit04Architecture.swift`.
        """#)

        DocText(#"""
        §5 Hardware requirements — Partial (`tarwin/spec-audit/foundation/05-hardware-requirements`) — `spec-audit/foundation/SpecAudit05HardwareRequirements.swift`.
        """#)

        DocText(#"""
        §6 Boot — Partial (`tarwin/spec-audit/foundation/06-boot`) — `spec-audit/foundation/SpecAudit06Boot.swift`.
        """#)

        DocText(#"""
        §7 Images and the loader — Mechanism (`tarwin/spec-audit/foundation/07-images-and-the-loader`) — `spec-audit/foundation/SpecAudit07ImagesAndTheLoader.swift`.
        """#)

        DocText(#"""
        §8 The Swift kernel profile — Partial (`tarwin/spec-audit/foundation/08-the-swift-kernel-profile`) — `spec-audit/foundation/SpecAudit08TheSwiftKernelProfile.swift`.
        """#)

        DocText(#"""
        §9 Objects, handles and rights — Mechanism (`tarwin/spec-audit/foundation/09-objects-handles-and-rights`) — `spec-audit/foundation/SpecAudit09ObjectsHandlesAndRights.swift`.
        """#)

        DocText(#"""
        §10 System calls — Mechanism (`tarwin/spec-audit/foundation/10-system-calls`) — `spec-audit/foundation/SpecAudit10SystemCalls.swift`.
        """#)

        DocText(#"""
        §11 Processes, jobs and threads — Mechanism (`tarwin/spec-audit/foundation/11-processes-jobs-and-threads`) — `spec-audit/foundation/SpecAudit11ProcessesJobsAndThreads.swift`.
        """#)

        DocText(#"""
        §12 Scheduling — Mechanism (`tarwin/spec-audit/foundation/12-scheduling`) — `spec-audit/foundation/SpecAudit12Scheduling.swift`.
        """#)

        DocText(#"""
        §13 Virtual memory — Mechanism (`tarwin/spec-audit/foundation/13-virtual-memory`) — `spec-audit/foundation/SpecAudit13VirtualMemory.swift`.
        """#)

        DocText(#"""
        §14 Kernel memory allocation — Partial (`tarwin/spec-audit/foundation/14-kernel-memory-allocation`) — `spec-audit/foundation/SpecAudit14KernelMemoryAllocation.swift`.
        """#)

        DocText(#"""
        §15 Synchronization — Mechanism (`tarwin/spec-audit/foundation/15-synchronization`) — `spec-audit/foundation/SpecAudit15Synchronization.swift`.
        """#)

        DocText(#"""
        §16 Inter-process communication — Mechanism (`tarwin/spec-audit/foundation/16-inter-process-communication`) — `spec-audit/foundation/SpecAudit16InterProcessCommunication.swift`.
        """#)

        DocText(#"""
        §17 Time and timers — Partial (`tarwin/spec-audit/foundation/17-time-and-timers`) — `spec-audit/foundation/SpecAudit17TimeAndTimers.swift`.
        """#)

        DocText(#"""
        §18 Interrupts, exceptions and traps — Partial (`tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps`) — `spec-audit/foundation/SpecAudit18InterruptsExceptionsAndTraps.swift`.
        """#)

        DocText("Specification audit — systems sections").docHeading(2).tocID("catalogue-spec-audit-systems")

        DocText(#"""
        Tarwin specification audit — systems (`tarwin/spec-audit/systems`) — `spec-audit/systems/SystemsSpecAuditIndex.swift`.
        """#)

        DocText(#"""
        Tarwin systems specification audit verification (`tarwin/spec-audit/systems/conversion-verification`) — `spec-audit/systems/SystemsSpecAuditConversionVerification.swift`.
        """#)

        DocText(#"""
        §19 Device access and the kernel side of DeviceKit — Partial (`tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit`) — `spec-audit/systems/Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift`.
        """#)

        DocText(#"""
        §20 Storage — Partial (`tarwin/spec-audit/systems/20-storage`) — `spec-audit/systems/Section20StorageAudit.swift`.
        """#)

        DocText(#"""
        §21 Networking — Partial (`tarwin/spec-audit/systems/21-networking`) — `spec-audit/systems/Section21NetworkingAudit.swift`.
        """#)

        DocText(#"""
        §22 GPU and accelerator support — Partial (`tarwin/spec-audit/systems/22-gpu-and-accelerator-support`) — `spec-audit/systems/Section22GPUAndAcceleratorSupportAudit.swift`.
        """#)

        DocText(#"""
        §23 The hypervisor — Partial (`tarwin/spec-audit/systems/23-the-hypervisor`) — `spec-audit/systems/Section23HypervisorAudit.swift`.
        """#)

        DocText(#"""
        §24 The reference virtual machine monitor — Partial (`tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor`) — `spec-audit/systems/Section24ReferenceVirtualMachineMonitorAudit.swift`.
        """#)

        DocText(#"""
        §25 Security — Partial (`tarwin/spec-audit/systems/25-security`) — `spec-audit/systems/Section25SecurityAudit.swift`.
        """#)

        DocText(#"""
        §26 Power and thermal management — Mechanism (`tarwin/spec-audit/systems/26-power-and-thermal-management`) — `spec-audit/systems/Section26PowerAndThermalManagementAudit.swift`.
        """#)

        DocText(#"""
        §27 Probes — Partial (`tarwin/spec-audit/systems/27-probes`) — `spec-audit/systems/Section27ProbesAudit.swift`.
        """#)

        DocText(#"""
        §28 Observability and debugging — Partial (`tarwin/spec-audit/systems/28-observability-and-debugging`) — `spec-audit/systems/Section28ObservabilityAndDebuggingAudit.swift`.
        """#)

        DocText(#"""
        §29 Updates and soft reboot — Mechanism (`tarwin/spec-audit/systems/29-updates-and-soft-reboot`) — `spec-audit/systems/Section29UpdatesAndSoftRebootAudit.swift`.
        """#)

        DocText(#"""
        §30 Panics, watchdogs and recovery — Partial (`tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery`) — `spec-audit/systems/Section30PanicsWatchdogsAndRecoveryAudit.swift`.
        """#)

        DocText(#"""
        §31 LibTessera on Tarwin — Partial (`tarwin/spec-audit/systems/31-libtessera-on-tarwin`) — `spec-audit/systems/Section31LibTesseraOnTarwinAudit.swift`.
        """#)

        DocText(#"""
        §32 Limits — Partial (`tarwin/spec-audit/systems/32-limits`) — `spec-audit/systems/Section32LimitsAudit.swift`.
        """#)

        DocText(#"""
        §33 Versioning — Mechanism (`tarwin/spec-audit/systems/33-versioning`) — `spec-audit/systems/Section33VersioningAudit.swift`.
        """#)

        DocText(#"""
        §34 Conformance and performance — Gap (`tarwin/spec-audit/systems/34-conformance-and-performance`) — `spec-audit/systems/Section34ConformanceAndPerformanceAudit.swift`.
        """#)

        DocText(#"""
        §35 Diagnostics — Partial (`tarwin/spec-audit/systems/35-diagnostics`) — `spec-audit/systems/Section35DiagnosticsAudit.swift`.
        """#)

        DocText("Validation and operator guides").docHeading(2).tocID("catalogue-validation")

        DocText(#"""
        Tarwin validation, boot and hosted operation (`tarwin/validation`) — `validation/ValidationGuide.swift`.
        """#)

        DocText(#"""
        Tarwin operator-guide conversion integrity (`tarwin/validation/conversion-integrity`) — `validation/ConversionIntegrity.swift`.
        """#)

        DocText(#"""
        Tarwin 26.11.1 acceptance (`tarwin/validation/acceptance`) — `validation/AcceptanceConformance.swift`.
        """#)

        DocText(#"""
        Conformance guest (`tarwin/validation/conformance-guest`) — `validation/ConformanceGuest.swift`.
        """#)

        DocText(#"""
        HOSTED composition checks (`tarwin/validation/hosted-composition-checks`) — `validation/HostedCompositionChecks.swift`.
        """#)

        DocText(#"""
        Hosted conformance execution (`tarwin/validation/hosted-conformance-execution`) — `validation/HostedConformanceExecution.swift`.
        """#)

        DocText(#"""
        Hosted I/O acceptance: preflight and witnesses (`tarwin/validation/hosted-io-acceptance`) — `validation/HostedIOAcceptance.swift`.
        """#)

        DocText(#"""
        Tarwin malformed-input harnesses (`tarwin/validation/malformed-input-harnesses`) — `validation/MalformedInputHarnesses.swift`.
        """#)

        DocText(#"""
        Tarwin massive-scale conformance (`tarwin/validation/massive-scale-conformance`) — `validation/MassiveScaleConformance.swift`.
        """#)

        DocText("Package-owned validation probes and hosted harnesses").docHeading(3).tocID("catalogue-package-owned-validation")

        DocText(#"""
        GuestController (`tarwin/validation/virtio-guest-controller`) — `package-owned/VirtioGuestControllerValidation.swift`.
        """#)

        DocText(#"""
        aarch64 transfer probe (`tarwin/validation/aarch64-transfer-probe`) — `package-owned/AArch64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        UEFI firmware interop (`tarwin/validation/uefi-firmware-interop`) — `package-owned/FirmwareProbeValidation.swift`.
        """#)

        DocText(#"""
        rv64 transfer probe (`tarwin/validation/rv64-transfer-probe`) — `package-owned/RV64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        VHE host exception probe (`tarwin/validation/vhe-host-exception-probe`) — `package-owned/VHEProbeValidation.swift`.
        """#)

        DocText(#"""
        x64 transfer probe (`tarwin/validation/x64-transfer-probe`) — `package-owned/X64TransferProbeValidation.swift`.
        """#)

        DocText(#"""
        Hosted block device (H4) (`tarwin/validation/hosted-block-device`) — `package-owned/HostedBlockDeviceValidation.swift`.
        """#)

        DocText(#"""
        AArch64 stage-2 execution diagnostic (`tarwin/validation/aarch64-stage-two-execution`) — `package-owned/ArmStageTwoProbeValidation.swift`.
        """#)

        DocText(#"""
        Guest-entry and second-level translation diagnostics (§23.2–3) (`tarwin/validation/stage-two-translation-diagnostics`) — `package-owned/StageTwoHarnessValidation.swift`.
        """#)

        DocText(#"""
        The VMX machine monitor (§23.3, decision HV-026) (`tarwin/validation/vmx-machine-monitor`) — `package-owned/VMXMachineValidation.swift`.
        """#)

        DocText(#"""
        Hosted image loading (`tarwin/validation/hosted-image-loading`) — `package-owned/HostedImageLoadingValidation.swift`.
        """#)

        DocText(#"""
        Loader execution probe (`tarwin/validation/loader-execution-probe`) — `package-owned/LoaderExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        Disposable QEMU signing fixture (`tarwin/validation/qemu-signing-fixture`) — `package-owned/SignFixtureValidation.swift`.
        """#)

        DocText(#"""
        Hosted Tarwin memory (`tarwin/validation/hosted-memory`) — `package-owned/HostedTarwinMemoryValidation.swift`.
        """#)

        DocText(#"""
        Hosted network endpoints and filtering (H4) (`tarwin/validation/hosted-network-endpoints`) — `package-owned/HostedNetworkValidation.swift`.
        """#)

        DocText(#"""
        tarwin-net adversarial audit vs Tarwin.md §21 and LibTessera.md §15 (`tarwin/validation/net-adversarial-audit`) — `package-owned/TarwinNetAuditValidation.swift`.
        """#)

        DocText(#"""
        Native hit probe (`tarwin/validation/native-hit-probe`) — `package-owned/NativeHitProbeValidation.swift`.
        """#)

        DocText(#"""
        Security execution probe (`tarwin/validation/security-execution-probe`) — `package-owned/SecurityExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        Speculation execution probe (`tarwin/validation/speculation-execution-probe`) — `package-owned/SpeculationExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        Hosted gate protocol, version 1 (`tarwin/validation/hosted-gate-protocol`) — `package-owned/HostedGateProtocolValidation.swift`.
        """#)

        DocText(#"""
        Execution code in a firmware guest (`tarwin/validation/execution-code-firmware-guest`) — `package-owned/ExecutionProbeValidation.swift`.
        """#)

        DocText(#"""
        System calls from a user process, on a target (`tarwin/validation/user-trap-probe`) — `package-owned/UserTrapProbeValidation.swift`.
        """#)

        DocText(#"""
        Hosted TRFS mount and shared folders (H4) (`tarwin/validation/hosted-trfs-mount-shared-folders`) — `package-owned/HostedTRFSValidation.swift`.
        """#)

        DocText(#"""
        Debug guest storage check (`tarwin/validation/debug-guest-storage-check`) — `package-owned/GuestIOValidation.swift`.
        """#)

        DocText(#"""
        Platform implementation status — 26.11.1 (`tarwin/validation/platform-implementation-status`) — `package-owned/PlatformImplementationStatus.swift`.
        """#)

        DocText(#"""
        Tarwin conformance harness (`tarwin/conformance/harness`) — `conformance/ConformanceHarness.swift`.
        """#)

        DocText(#"""
        Tarwin limit conformance (`tarwin/conformance/limits`) — `conformance/LimitEvidence.swift`.
        """#)

        DocText(#"""
        Tarwin performance evidence (`tarwin/conformance/performance`) — `conformance/PerformanceEvidence.swift`.
        """#)

        DocText("Boot and release-packaging operator contracts").docHeading(2).tocID("catalogue-package-owned")

        DocText(#"""
        Processor startup and machine security (`tarwin/boot/processor-startup`) — `tarwin-boot/ProcessorStartup.swift`.
        """#)

        DocText(#"""
        Kernel boot handoff (`tarwin/boot/handoff`) — `tarwin-boot/BootHandoff.swift`.
        """#)

        DocText(#"""
        Measured boot and firmware services (`tarwin/boot/measured-boot`) — `tarwin-boot/MeasuredBoot.swift`.
        """#)

        DocText(#"""
        Early debug console authority (`tarwin/boot/early-debug-console`) — `tarwin-boot/EarlyDebugConsole.swift`.
        """#)

        DocText(#"""
        End-to-end QEMU boot validation (`tarwin/boot/end-to-end-validation`) — `package-owned/EndToEndBootValidation.swift`.
        """#)

        DocText(#"""
        tarboot raw payload for SoC boot chains (`tarwin/boot/soc-chain-operator-contract`) — `package-owned/SoCChainOperatorContract.swift`.
        """#)

        DocText(#"""
        tarboot as a PE32+ UEFI application (`tarwin/boot/uefi-chain-operator-contract`) — `package-owned/UEFIChainOperatorContract.swift`.
        """#)

        DocText(#"""
        packaging (`tarwin/release-packaging`) — `package-owned/ReleasePackaging.swift`.
        """#)

        DocText("libtessera pages").docHeading(2).tocID("catalogue-libtessera")

        DocText(#"""
        LibTessera native architecture (`tarwin/libtessera/architecture`) — `libtessera/Architecture.swift`.
        """#)

        DocText(#"""
        LibTessera channel wire format (`tarwin/libtessera/wire-format`) — `libtessera/WireFormat.swift`.
        """#)

        DocText(#"""
        LibTessera submission rings (`tarwin/libtessera/submission-rings`) — `libtessera/SubmissionRings.swift`.
        """#)

        DocText(#"""
        LibTessera System services (`tarwin/libtessera/system-services`) — `libtessera/SystemServices.swift`.
        """#)

        DocText(#"""
        LibTessera startup and runtime (`tarwin/libtessera/startup-runtime`) — `libtessera/StartupAndRuntime.swift`.
        """#)

        DocText(#"""
        LibTessera user trace rings (`tarwin/libtessera/trace-rings`) — `libtessera/TraceRings.swift`.
        """#)

        DocText(#"""
        LibTessera grants and presence (`tarwin/libtessera/grants-presence`) — `libtessera/GrantsAndPresence.swift`.
        """#)

        DocText(#"""
        LibTessera network endpoints (`tarwin/libtessera/network-endpoints`) — `libtessera/NetworkEndpoints.swift`.
        """#)

        DocText(#"""
        LibTessera stream formats (`tarwin/libtessera/stream-formats`) — `libtessera/StreamFormats.swift`.
        """#)

        DocText(#"""
        LibTessera performance sessions (`tarwin/libtessera/performance-sessions`) — `libtessera/PerformanceSessions.swift`.
        """#)

        DocText("Release packaging subsystem").docHeading(2).tocID("catalogue-packaging")

        DocText(#"""
        Tarwin release packaging (`tarwin/packaging`) — `packaging/PackagingGuide.swift`.
        """#)

        DocText(#"""
        Tarwin mirror distribution (`tarwin/packaging/mirror-distribution`) — `packaging/MirrorDistribution.swift`.
        """#)

        DocText(#"""
        Tarwin packaging operations (`tarwin/packaging/operations`) — `packaging/PackagingOperations.swift`.
        """#)

        DocText(#"""
        Tarwin release artifacts (`tarwin/packaging/release-artifacts`) — `packaging/ReleaseArtifacts.swift`.
        """#)

        DocText("tarboot boot chain").docHeading(2).tocID("catalogue-tarboot")

        DocText(#"""
        tarboot boot-chain architecture (`tarwin/tarboot/architecture`) — `tarboot/Architecture.swift`.
        """#)

        DocText(#"""
        tarboot measured boot and handoff (`tarwin/tarboot/measured-boot-handoff`) — `tarboot/MeasuredBootHandoff.swift`.
        """#)

        DocText(#"""
        tarboot platform admission (`tarwin/tarboot/platform-admission`) — `tarboot/PlatformAdmission.swift`.
        """#)

        DocText(#"""
        tarboot native-image admission evidence (`tarwin/tarboot/image-admission-evidence`) — `tarboot/BootImageAdmissionEvidence.swift`.
        """#)

        DocText(#"""
        tarboot kernel command options (`tarwin/tarboot/kernel-command-options`) — `tarboot/BootCommandOptions.swift`.
        """#)

        DocText(#"""
        tarboot kernel placement (`tarwin/tarboot/kernel-placement`) — `tarboot/KernelPlacement.swift`.
        """#)

        DocText("Driver contracts").docHeading(2).tocID("catalogue-drivers")

        DocText(#"""
        Driver evidence and ownership (`tarwin/drivers/evidence-ownership`) — `drivers/DriverEvidenceModel.swift`.
        """#)

        DocText(#"""
        Zoned storage drivers (`tarwin/drivers/zoned-storage`) — `drivers/ZonedStorage.swift`.
        """#)

        DocText(#"""
        SCMI platform sensors (`tarwin/drivers/scmi-sensors`) — `drivers/SCMISensors.swift`.
        """#)

        DocText(#"""
        ACPI thermal evidence (`tarwin/drivers/acpi-thermal-evidence`) — `drivers/ACPIThermalEvidence.swift`.
        """#)

        DocText(#"""
        ACPI thermal relationships (`tarwin/drivers/acpi-thermal-relationships`) — `drivers/ACPIThermalRelationships.swift`.
        """#)

        DocText(#"""
        SPI and the PL022 controller (`tarwin/drivers/spi-pl022`) — `drivers/PL022SPI.swift`.
        """#)

        DocText(#"""
        DesignWare I2C high-speed mode (`tarwin/drivers/designware-i2c-high-speed`) — `drivers/DesignWareI2CHighSpeed.swift`.
        """#)

        DocText(#"""
        GPIO-controlled SPI chip selects (`tarwin/drivers/spi-gpio-chip-selects`) — `drivers/GPIOSPIChipSelects.swift`.
        """#)

        DocText(#"""
        GPIO pin muxing (`tarwin/drivers/pin-control-gpio`) — `drivers/PinControlGPIO.swift`.
        """#)

        DocText("aarch64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-aarch64")

        DocText(#"""
        Tarwin aarch64 architecture (`tarwin/arch-aarch64`) — `tarwin-arch-aarch64/ArchitectureOverview.swift`.
        """#)

        DocText(#"""
        aarch64 execution protection (`tarwin/arch-aarch64/execution-protection`) — `tarwin-arch-aarch64/ExecutionProtection.swift`.
        """#)

        DocText(#"""
        aarch64 firmware, power and hypervisor boundary (`tarwin/arch-aarch64/firmware-power-hypervisor`) — `tarwin-arch-aarch64/FirmwarePowerHypervisor.swift`.
        """#)

        DocText(#"""
        aarch64 interrupts and time (`tarwin/arch-aarch64/interrupts-time`) — `tarwin-arch-aarch64/InterruptsAndTime.swift`.
        """#)

        DocText(#"""
        aarch64 memory and translation (`tarwin/arch-aarch64/memory-translation`) — `tarwin-arch-aarch64/MemoryAndTranslation.swift`.
        """#)

        DocText(#"""
        aarch64 stage-two translation control (`tarwin/arch-aarch64/stage-two-translation-control`) — `tarwin-arch-aarch64/HypervisorStageTwoTranslation.swift`.
        """#)

        DocText(#"""
        aarch64 nested virtualization (`tarwin/arch-aarch64/nested-virtualization`) — `tarwin-arch-aarch64/NestedVirtualization.swift`.
        """#)

        DocText(#"""
        aarch64 Arm CCA realms (`tarwin/arch-aarch64/arm-cca-realms`) — `tarwin-arch-aarch64/ConfidentialComputing.swift`.
        """#)

        DocText("Tarwin arch hosted pages").docHeading(2).tocID("catalogue-tarwin-arch-hosted")

        DocText(#"""
        Hosted translation-cache validation (`tarwin/arch-hosted/memory-validation`) — `tarwin-arch-hosted/HostedMemoryValidation.swift`.
        """#)

        DocText(#"""
        Hosted protected-memory validation (`tarwin/arch-hosted/protected-memory`) — `tarwin-arch-hosted/HostedProtectedMemoryValidation.swift`.
        """#)

        DocText(#"""
        Hosted TPM protected-state validation (`tarwin/arch-hosted/tpm-protected-state`) — `tarwin-arch-hosted/HostedTPMProtectedStateValidation.swift`.
        """#)

        DocText(#"""
        Hosted device-interrupt validation (`tarwin/arch-hosted/device-interrupts`) — `tarwin-arch-hosted/HostedDeviceInterruptValidation.swift`.
        """#)

        DocText(#"""
        Hosted doorbell validation (`tarwin/arch-hosted/device-doorbells`) — `tarwin-arch-hosted/HostedDoorbellValidation.swift`.
        """#)

        DocText(#"""
        Hosted firmware validation (`tarwin/arch-hosted/device-firmware`) — `tarwin-arch-hosted/HostedFirmwareValidation.swift`.
        """#)

        DocText(#"""
        Hosted serial-console validation (`tarwin/arch-hosted/serial-console`) — `tarwin-arch-hosted/HostedBootConsoleValidation.swift`.
        """#)

        DocText(#"""
        Hosted runtime-services validation (`tarwin/arch-hosted/runtime-services`) — `tarwin-arch-hosted/HostedRuntimeServicesValidation.swift`.
        """#)

        DocText(#"""
        Hosted panic validation (`tarwin/arch-hosted/panic`) — `tarwin-arch-hosted/HostedPanicValidation.swift`.
        """#)

        DocText("rv64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-rv64")

        DocText(#"""
        Tarwin rv64 architecture port (`tarwin/arch/rv64`) — `tarwin-arch-rv64/ArchitecturePort.swift`.
        """#)

        DocText(#"""
        rv64 control flow and hypervisor boundary (`tarwin/arch/rv64/control-flow-hypervisor`) — `tarwin-arch-rv64/ControlFlowHypervisor.swift`.
        """#)

        DocText(#"""
        rv64 interrupts, time and power (`tarwin/arch/rv64/interrupts-time-power`) — `tarwin-arch-rv64/InterruptsTimePower.swift`.
        """#)

        DocText(#"""
        rv64 translation and memory ownership (`tarwin/arch/rv64/translation`) — `tarwin-arch-rv64/TranslationMemory.swift`.
        """#)

        DocText(#"""
        Tarwin rv64 IOMMU (`tarwin/arch/rv64/iommu`) — `tarwin-arch-rv64/IOMMU.swift`.
        """#)

        DocText("x64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-x64")

        DocText(#"""
        Tarwin x64 architecture port (`tarwin/arch-x64`) — `tarwin-arch-x64/X64ArchitectureOverview.swift`.
        """#)

        DocText(#"""
        x64 instruction-cache publication (`tarwin/arch-x64/instruction-cache`) — `tarwin-arch-x64/X64InstructionCacheGuide.swift`.
        """#)

        DocText(#"""
        x64 cache maintenance (`tarwin/arch-x64/cache-maintenance`) — `tarwin-arch-x64/X64CacheMaintenanceGuide.swift`.
        """#)

        DocText(#"""
        x64 retired-instruction meter (`tarwin/arch-x64/instruction-meter`) — `tarwin-arch-x64/X64InstructionMeterGuide.swift`.
        """#)

        DocText(#"""
        x64 native-probe machine boundary (`tarwin/arch-x64/native-probes`) — `tarwin-arch-x64/X64NativeProbeGuide.swift`.
        """#)

        DocText(#"""
        x64 counters, stop stacks and translation evidence (`tarwin/arch-x64/counters-stacks-evidence`) — `tarwin-arch-x64/X64CounterStacksEvidenceGuide.swift`.
        """#)

        DocText(#"""
        x64 confidential computing evidence (`tarwin/arch-x64/confidential-computing`) — `tarwin-arch-x64/X64ConfidentialComputingGuide.swift`.
        """#)

        DocText(#"""
        x64 virtualization activation (`tarwin/arch-x64/virtualization-activation`) — `tarwin-arch-x64/X64VirtualizationActivationGuide.swift`.
        """#)

        DocText(#"""
        x64 memory types and PAT publication (`tarwin/arch-x64/memory-types`) — `tarwin-arch-x64/X64MemoryTypeGuide.swift`.
        """#)

        DocText(#"""
        x64 call-chain capture (`tarwin/arch-x64/call-chain-capture`) — `tarwin-arch-x64/X64CallChainCaptureGuide.swift`.
        """#)

        DocText(#"""
        x64 frequency control (`tarwin/arch-x64/frequency-control`) — `tarwin-arch-x64/X64FrequencyControlGuide.swift`.
        """#)

        DocText(#"""
        x64 I/O permissions (`tarwin/arch-x64/io-permissions`) — `tarwin-arch-x64/X64IOPermissionsGuide.swift`.
        """#)

        DocText(#"""
        x64 nested virtualization evidence (`tarwin/arch-x64/nested-virtualization`) — `tarwin-arch-x64/X64NestedVirtualizationGuide.swift`.
        """#)

        DocText(#"""
        x64 VT-d device isolation (`tarwin/arch-x64/vtd-isolation`) — `tarwin-arch-x64/X64VtdIsolationGuide.swift`.
        """#)

        DocText("Tarwin block pages").docHeading(2).tocID("catalogue-tarwin-block")

        DocText(#"""
        Tarwin block storage architecture (`tarwin/block/architecture`) — `tarwin-block/Architecture.swift`.
        """#)

        DocText(#"""
        Tarwin block QoS and kernel ports (`tarwin/block/qos-kernel-ports`) — `tarwin-block/QosAndKernelPorts.swift`.
        """#)

        DocText("DeviceKit and device access").docHeading(2).tocID("catalogue-tarwin-device")

        DocText(#"""
        Tarwin device subsystem (`tarwin/device`) — `tarwin-device/Index.swift`.
        """#)

        DocText(#"""
        Tarwin device access (`tarwin/device/access`) — `tarwin-device/DeviceAccess.swift`.
        """#)

        DocText(#"""
        Device hot-plug reconciliation (`tarwin/device/hotplug`) — `tarwin-device/Hotplug.swift`.
        """#)

        DocText(#"""
        DeviceKit kernel side (`tarwin/device/kernel`) — `tarwin-device/KernelSide.swift`.
        """#)

        DocText(#"""
        Transparent driver restart (`tarwin/device/restart`) — `tarwin-device/Restart.swift`.
        """#)

        DocText("GPU and acceleration").docHeading(2).tocID("catalogue-tarwin-gpu")

        DocText(#"""
        Tarwin GPU and acceleration (`tarwin/gpu`) — `tarwin-gpu/GpuAndAcceleration.swift`.
        """#)

        DocText(#"""
        GPU contexts, resources and programs (`tarwin/gpu/contexts-objects`) — `tarwin-gpu/ContextsResourcesPrograms.swift`.
        """#)

        DocText(#"""
        GPU fences and doorbells (`tarwin/gpu/fences-doorbells`) — `tarwin-gpu/FencesAndDoorbells.swift`.
        """#)

        DocText(#"""
        GPU memory charging and apertures (`tarwin/gpu/memory`) — `tarwin-gpu/MemoryChargingAndApertures.swift`.
        """#)

        DocText(#"""
        GPU submission and queues (`tarwin/gpu/queues`) — `tarwin-gpu/QueuesAndSubmission.swift`.
        """#)

        DocText("Hypervisor").docHeading(2).tocID("catalogue-tarwin-hv")

        DocText(#"""
        Tarwin hypervisor object and admission model (`tarwin/hv/model`) — `tarwin-hv/HypervisorModel.swift`.
        """#)

        DocText(#"""
        Tarwin nested virtualization architecture (`tarwin/hv/nested`) — `tarwin-hv/NestedVirtualization.swift`.
        """#)

        DocText(#"""
        Tarwin aarch64 virtual CPU run path (`tarwin/hv/arm-run-path`) — `tarwin-hv/ArmRunPath.swift`.
        """#)

        DocText(#"""
        Tarwin rv64 virtual CPU run path (`tarwin/hv/rv-run-path`) — `tarwin-hv/RVRunPath.swift`.
        """#)

        DocText("Images and boot artifacts").docHeading(2).tocID("catalogue-tarwin-image")

        DocText(#"""
        Tarwin image and boot artifacts (`tarwin/image`) — `tarwin-image/TarwinImageDocumentation.swift`.
        """#)

        DocText(#"""
        Boot-set composition and signing (`tarwin/image/composition`) — `tarwin-image/BootSetComposition.swift`.
        """#)

        DocText(#"""
        Kernel image memory model (`tarwin/image/kernel-memory-model`) — `tarwin-image/KernelMemoryModel.swift`.
        """#)

        DocText(#"""
        Boot options and kernel handoff (`tarwin/image/boot-options`) — `tarwin-image/BootOptionsHandoff.swift`.
        """#)

        DocText(#"""
        Tarwin native image format (`tarwin/image/format`) — `tarwin-image/NativeImageFormat.swift`.
        """#)

        DocText(#"""
        Tarwin artifact verification pipeline (`tarwin/image/verification`) — `tarwin-image/ArtifactVerification.swift`.
        """#)

        DocText(#"""
        tarwin-image (`tarwin/image/operator-contract`) — `package-owned/ImageOperatorContract.swift`.
        """#)

        DocText("Inter-process communication").docHeading(2).tocID("catalogue-tarwin-ipc")

        DocText(#"""
        Tarwin IPC (`tarwin/ipc`) — `tarwin-ipc/IPCOverview.swift`.
        """#)

        DocText(#"""
        Tarwin IPC channels (`tarwin/ipc/channels`) — `tarwin-ipc/IPCChannels.swift`.
        """#)

        DocText(#"""
        The Tarwin IPC kernel composition (`tarwin/ipc/kernel`) — `tarwin-ipc/IPCKernelComposition.swift`.
        """#)

        DocText(#"""
        Tarwin IPC large messages (`tarwin/ipc/large-messages`) — `tarwin-ipc/IPCLargeMessages.swift`.
        """#)

        DocText(#"""
        Tarwin IPC observers and timers (`tarwin/ipc/observers`) — `tarwin-ipc/IPCObserversAndTimers.swift`.
        """#)

        DocText(#"""
        Tarwin IPC ports and rings (`tarwin/ipc/ports-and-rings`) — `tarwin-ipc/IPCPortsAndRings.swift`.
        """#)

        DocText(#"""
        The Tarwin IPC round-trip gate (`tarwin/ipc/round-trip`) — `tarwin-ipc/IPCRoundTrip.swift`.
        """#)

        DocText(#"""
        Tarwin kernel-started services (`tarwin/ipc/services`) — `tarwin-ipc/IPCServices.swift`.
        """#)

        DocText(#"""
        Tarwin synchronous IPC (`tarwin/ipc/synchronous-calls`) — `tarwin-ipc/IPCSynchronousCalls.swift`.
        """#)

        DocText("Kernel core").docHeading(2).tocID("catalogue-kcore")

        DocText(#"""
        kcore kernel primitives (`tarwin/kcore/primitives`) — `kcore/KernelCorePrimitives.swift`.
        """#)

        DocText(#"""
        kcore synchronization (`tarwin/kcore/synchronization`) — `kcore/KernelCoreSynchronization.swift`.
        """#)

        DocText(#"""
        Swift kernel profile (`tarwin/kcore/kernel-profile`) — `kcore/SwiftKernelProfile.swift`.
        """#)

        DocText("Tarwin loader pages").docHeading(2).tocID("catalogue-tarwin-loader")

        DocText(#"""
        Tarwin native image wire format (`tarwin/loader/image-wire`) — `tarwin-loader/ImageWireFormat.swift`.
        """#)

        DocText(#"""
        Tarwin image integrity and paging proofs (`tarwin/loader/integrity`) — `tarwin-loader/ImageIntegrity.swift`.
        """#)

        DocText(#"""
        Tarwin sealed-code integrity (`tarwin/loader/sealed-code-integrity`) — `tarwin-loader/SealedCodeIntegrity.swift`.
        """#)

        DocText(#"""
        Tarwin process closure loading (`tarwin/loader/process-closure-loading`) — `tarwin-loader/ProcessClosureLoading.swift`.
        """#)

        DocText(#"""
        Tarwin process startup (`tarwin/loader/process-startup`) — `tarwin-loader/ProcessStartup.swift`.
        """#)

        DocText("Memory management").docHeading(2).tocID("catalogue-tarwin-mm")

        DocText(#"""
        Tarwin memory management (`tarwin/memory`) — `tarwin-mm/MemoryManagement.swift`.
        """#)

        DocText(#"""
        Tarwin reclaim pressure passes (`tarwin/memory/reclaim-pressure`) — `tarwin-mm/ReclaimPressure.swift`.
        """#)

        DocText(#"""
        Tarwin compressed backing formats (`tarwin/memory/compressed-backing`) — `tarwin-mm/CompressedBacking.swift`.
        """#)

        DocText("Networking").docHeading(2).tocID("catalogue-tarwin-net")

        DocText(#"""
        Tarwin network architecture (`tarwin/net/architecture`) — `tarwin-net/NetworkingArchitecture.swift`.
        """#)

        DocText(#"""
        Hosted Tarwin networking (`tarwin/net/hosted`) — `tarwin-net/HostedComposition.swift`.
        """#)

        DocText(#"""
        Tarwin transport protocols (`tarwin/net/transport`) — `tarwin-net/TransportProtocols.swift`.
        """#)

        DocText(#"""
        TCP Fast Open (`tarwin/net/tcp-fast-open`) — `tarwin-net/TcpFastOpen.swift`.
        """#)

        DocText("Objects, handles and rights").docHeading(2).tocID("catalogue-tarwin-object")

        DocText(#"""
        Tarwin handles and rights (`tarwin/object-handles`) — `tarwin-object/HandlesAndRights.swift`.
        """#)

        DocText(#"""
        Tarwin objects, signals and lifetime (`tarwin/object-model`) — `tarwin-object/ObjectModel.swift`.
        """#)

        DocText(#"""
        Tarwin revocation and exact cancellation (`tarwin/object-revocation`) — `tarwin-object/Revocation.swift`.
        """#)

        DocText(#"""
        Tarwin Ring objects (`tarwin/object-rings`) — `tarwin-object/RingObjects.swift`.
        """#)

        DocText("Panics, watchdogs and recovery").docHeading(2).tocID("catalogue-tarwin-panic")

        DocText(#"""
        Tarwin panic architecture (`tarwin/panic/architecture`) — `tarwin-panic/PanicArchitecture.swift`.
        """#)

        DocText(#"""
        Critical-service supervision (`tarwin/panic/critical-services`) — `tarwin-panic/CriticalServiceSupervision.swift`.
        """#)

        DocText(#"""
        Tarwin recovery operations (`tarwin/panic/recovery`) — `tarwin-panic/RecoveryOperations.swift`.
        """#)

        DocText(#"""
        Tarwin panic and recovery validation (`tarwin/panic/validation`) — `tarwin-panic/RecoveryValidation.swift`.
        """#)

        DocText(#"""
        Tarwin recovery cable (`tarwin/panic/recovery-cable`) — `tarwin-panic/RecoveryCable.swift`.
        """#)

        DocText(#"""
        tarwin-panic (`tarwin/panic/operator-contract`) — `package-owned/PanicRecoveryOperatorContract.swift`.
        """#)

        DocText("Tarwin power pages").docHeading(2).tocID("catalogue-tarwin-power")

        DocText(#"""
        Tarwin power architecture (`tarwin/power/architecture`) — `tarwin-power/PowerArchitecture.swift`.
        """#)

        DocText(#"""
        Energy, clocks and firmware power (`tarwin/power/energy-clocks`) — `tarwin-power/EnergyClocks.swift`.
        """#)

        DocText(#"""
        Suspend and wake (`tarwin/power/suspend-wake`) — `tarwin-power/SuspendWake.swift`.
        """#)

        DocText(#"""
        Thermal zones and frequency (`tarwin/power/thermal-frequency`) — `tarwin-power/ThermalFrequency.swift`.
        """#)

        DocText("Probes").docHeading(2).tocID("catalogue-tarwin-probe")

        DocText(#"""
        Tarwin probe kernel integration (`tarwin/probes/kernel-integration`) — `tarwin-probe/KernelIntegration.swift`.
        """#)

        DocText(#"""
        Tarwin signed probe pipeline (`tarwin/probes/signed-pipeline`) — `tarwin-probe/SignedProbePipeline.swift`.
        """#)

        DocText(#"""
        Tarwin probe verification and trust (`tarwin/probes/verification-trust`) — `tarwin-probe/VerificationAndTrust.swift`.
        """#)

        DocText("Scheduling").docHeading(2).tocID("catalogue-tarwin-sched")

        DocText(#"""
        Tarwin scheduler architecture (`tarwin/sched`) — `tarwin-sched/SchedulerArchitecture.swift`.
        """#)

        DocText(#"""
        Tarwin scheduler kernel composition (`tarwin/sched/kernel`) — `tarwin-sched/KernelComposition.swift`.
        """#)

        DocText(#"""
        Tarwin scheduling placement and energy (`tarwin/sched/placement-energy`) — `tarwin-sched/PlacementEnergy.swift`.
        """#)

        DocText(#"""
        Tarwin scheduler ports and validation (`tarwin/sched/ports-validation`) — `tarwin-sched/PortsValidation.swift`.
        """#)

        DocText(#"""
        Tarwin scheduler idle ports (`tarwin/sched/idle-ports`) — `tarwin-sched/IdlePorts.swift`.
        """#)

        DocText("Security").docHeading(2).tocID("catalogue-tarwin-security")

        DocText(#"""
        Tarwin security architecture (`tarwin/security`) — `tarwin-security/SecurityArchitecture.swift`.
        """#)

        DocText("Synchronization").docHeading(2).tocID("catalogue-tarwin-sync")

        DocText(#"""
        Tarwin synchronization architecture (`tarwin/sync/architecture`) — `tarwin-sync/SynchronizationArchitecture.swift`.
        """#)

        DocText(#"""
        Advanced Tarwin synchronization edges (`tarwin/sync/advanced`) — `tarwin-sync/AdvancedBlocking.swift`.
        """#)

        DocText(#"""
        Tarwin lock-free word rings (`tarwin/sync/lock-free-rings`) — `tarwin-sync/LockFreeRings.swift`.
        """#)

        DocText(#"""
        Tarwin queued spinlocks (`tarwin/sync/queued-spinlocks`) — `tarwin-sync/QueuedSpinLocks.swift`.
        """#)

        DocText("System calls").docHeading(2).tocID("catalogue-tarwin-syscall")

        DocText(#"""
        Tarwin channel system calls (`tarwin/syscall/channels`) — `tarwin-syscall/ChannelCallsGuide.swift`.
        """#)

        DocText(#"""
        Tarwin system-call dispatch (`tarwin/syscall/dispatch`) — `tarwin-syscall/SyscallDispatchGuide.swift`.
        """#)

        DocText(#"""
        Tarwin launch and diagnostics (`tarwin/syscall/launch-diagnostics`) — `tarwin-syscall/LaunchDiagnosticsGuide.swift`.
        """#)

        DocText(#"""
        Tarwin exception control (`tarwin/syscall/exception-control`) — `tarwin-syscall/ExceptionControlGuide.swift`.
        """#)

        DocText(#"""
        Tarwin streams and work intervals (`tarwin/syscall/streams-work-intervals`) — `tarwin-syscall/StreamWorkIntervalGuide.swift`.
        """#)

        DocText("Tasks and threads").docHeading(2).tocID("catalogue-tarwin-task")

        DocText(#"""
        Job policy lifecycle (`tarwin/task/job-policy-lifecycle`) — `tarwin-task/JobPolicyLifecycle.swift`.
        """#)

        DocText(#"""
        Thread execution registry (`tarwin/task/thread-execution-registry`) — `tarwin-task/ThreadExecutionRegistry.swift`.
        """#)

        DocText(#"""
        Process execution lifecycle (`tarwin/task/process-execution-lifecycle`) — `tarwin-task/ProcessExecutionLifecycle.swift`.
        """#)

        DocText(#"""
        Process shadow-stack configuration (`tarwin/task/process-shadow-stack-configuration`) — `tarwin-task/ProcessShadowStackConfiguration.swift`.
        """#)

        DocText(#"""
        Exception backtrace capture (`tarwin/task/exception-backtrace-capture`) — `tarwin-task/ExceptionBacktraceCapture.swift`.
        """#)

        DocText(#"""
        Exception delivery lifecycle (`tarwin/task/exception-delivery-lifecycle`) — `tarwin-task/ExceptionDeliveryLifecycle.swift`.
        """#)

        DocText(#"""
        Job freeze execution (`tarwin/task/job-freeze-execution`) — `tarwin-task/JobFreezeExecution.swift`.
        """#)

        DocText(#"""
        Job termination lifecycle (`tarwin/task/job-termination-lifecycle`) — `tarwin-task/JobTerminationLifecycle.swift`.
        """#)

        DocText("Time and timers").docHeading(2).tocID("catalogue-tarwin-time")

        DocText(#"""
        Tarwin time architecture (`tarwin/time/architecture`) — `tarwin-time/TimeArchitecture.swift`.
        """#)

        DocText(#"""
        Tarwin deep timers (`tarwin/time/deep-timers`) — `tarwin-time/DeepTimerArchitecture.swift`.
        """#)

        DocText(#"""
        Tarwin paravirtual timekeeping (`tarwin/time/paravirtual`) — `tarwin-time/ParavirtualTimekeeping.swift`.
        """#)

        DocText("Observability and tracing").docHeading(2).tocID("catalogue-tarwin-trace")

        DocText(#"""
        Tarwin observability and tracing (`tarwin/trace`) — `tarwin-trace/TraceIndex.swift`.
        """#)

        DocText(#"""
        Tarwin observability architecture (`tarwin/trace/architecture`) — `tarwin-trace/TraceArchitecture.swift`.
        """#)

        DocText(#"""
        Counters, sampling and Perfetto export (`tarwin/trace/counters-export`) — `tarwin-trace/TraceCountersExport.swift`.
        """#)

        DocText(#"""
        Panic recovery, dumps and remote debugging (`tarwin/trace/debug-recovery`) — `tarwin-trace/TraceDebugRecovery.swift`.
        """#)

        DocText(#"""
        Tarwin trace wire formats (`tarwin/trace/wire-formats`) — `tarwin-trace/TraceWireFormats.swift`.
        """#)

        DocText("Updates and soft reboot").docHeading(2).tocID("catalogue-tarwin-update")

        DocText(#"""
        Tarwin live activation (`tarwin/update/live-activation`) — `tarwin-update/LiveActivation.swift`.
        """#)

        DocText(#"""
        Tarwin soft reboot and trampoline (`tarwin/update/soft-reboot`) — `tarwin-update/SoftReboot.swift`.
        """#)

        DocText(#"""
        Tarwin update trains (`tarwin/update/trains`) — `tarwin-update/UpdateTrains.swift`.
        """#)

        DocText(#"""
        tarwin-update (`tarwin/update/operator-contract`) — `package-owned/UpdateOperatorContract.swift`.
        """#)

        DocText("TRFS storage").docHeading(2).tocID("catalogue-trfs")

        DocText(#"""
        TRFS storage (`tarwin/trfs`) — `trfs/TrfsDocumentationIndex.swift`.
        """#)

        DocText(#"""
        TRFS architecture (`tarwin/trfs/architecture`) — `trfs/Architecture.swift`.
        """#)

        DocText(#"""
        TRFS encryption and block devices (`tarwin/trfs/block-encryption`) — `trfs/BlockEncryption.swift`.
        """#)

        DocText(#"""
        TRFS on-disk format and recovery (`tarwin/trfs/format`) — `trfs/Format.swift`.
        """#)

        DocText(#"""
        TRFS kernel objects and memory (`tarwin/trfs/kernel-objects`) — `trfs/KernelObjects.swift`.
        """#)

        DocText(#"""
        TRFS server volumes and removable media (`tarwin/trfs/server-volumes`) — `trfs/ServerVolumes.swift`.
        """#)

        DocText(#"""
        TRFS validation and scale evidence (`tarwin/trfs/validation`) — `trfs/Validation.swift`.
        """#)

        DocText("Reference virtual machine monitor").docHeading(2).tocID("catalogue-tvmm")

        DocText(#"""
        TVMM architecture (`tarwin/tvmm/architecture`) — `tvmm/TVMMArchitecture.swift`.
        """#)

        DocText(#"""
        TVMM measured boot (`tarwin/tvmm/measured-boot`) — `tvmm/TVMMMeasuredBoot.swift`.
        """#)

        DocText(#"""
        TVMM snapshots and migration state (`tarwin/tvmm/snapshots`) — `tvmm/TVMMSnapshots.swift`.
        """#)

        DocText(#"""
        TVMM migration security (`tarwin/tvmm/migration-security`) — `tvmm/TVMMMigrationSecurity.swift`.
        """#)

        DocText(#"""
        TVMM host services (`tarwin/tvmm/host-services`) — `tvmm/TVMMHostServices.swift`.
        """#)

        DocText(#"""
        TVMM live migration (`tarwin/tvmm/live-migration`) — `tvmm/TVMMLiveMigration.swift`.
        """#)

        DocText("Package-owned architecture, wire and decision-source conversions").docHeading(2).tocID("catalogue-package-owned-source-contracts")

        DocText(#"""
        Tarwin changes (`tarwin/changes`) — `package-owned/TarwinChangeHistory.swift`.
        """#)

        DocText(#"""
        Proposed decisions for the train ledger (`tarwin/boot/package-decision-proposals`) — `package-owned/TarwinBootPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        MosaicDisplay 1 — paravirtual presentation on Tarwin (`tarwin/gpu/mosaic-display-paravirtual-presentation`) — `package-owned/MosaicDisplayParavirtualPresentation.swift`.
        """#)

        DocText(#"""
        Tarwin native image v1 — producer, signer and loader contract (`tarwin/loader/native-image-wire-source-contract`) — `package-owned/NativeImageWireSourceContract.swift`.
        """#)

        DocText(#"""
        Executable page integrity (`tarwin/loader/executable-page-integrity-source-contract`) — `package-owned/ExecutablePageIntegritySourceContract.swift`.
        """#)

        DocText(#"""
        tarwin-net composition layer — skeleton design (`tarwin/net/composition-layer-source-contract`) — `package-owned/TarwinNetCompositionLayerSourceContract.swift`.
        """#)

        DocText(#"""
        tarwin-net worker composition — design (`tarwin/net/worker-composition-source-contract`) — `package-owned/TarwinNetWorkerCompositionSourceContract.swift`.
        """#)

        DocText(#"""
        Object type decisions proposed for the train log (`tarwin/object/package-decision-proposals`) — `package-owned/TarwinObjectPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Panic, watchdog and recovery implementation decisions (`tarwin/panic/package-decision-proposals`) — `package-owned/TarwinPanicPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Power and thermal implementation decisions (`tarwin/power/package-decision-proposals`) — `package-owned/TarwinPowerPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        tarwin-probe implementation decisions (`tarwin/probe/package-decision-proposals`) — `package-owned/TarwinProbePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Security implementation decisions (`tarwin/security/package-decision-proposals`) — `package-owned/TarwinSecurityPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Synchronization decisions proposed for the train log (`tarwin/sync/package-decision-proposals`) — `package-owned/TarwinSyncPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Execution decisions proposed for the train log (`tarwin/syscall/package-decision-proposals`) — `package-owned/TarwinSyscallPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Task decisions proposed for the train log (`tarwin/task/package-decision-proposals`) — `package-owned/TarwinTaskPackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Time decisions proposed for the train log (`tarwin/time/package-decision-proposals`) — `package-owned/TarwinTimePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        tarwin-trace implementation decisions (`tarwin/trace/package-decision-proposals`) — `package-owned/TarwinTracePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        Update and versioning implementation decisions (`tarwin/update/package-decision-proposals`) — `package-owned/TarwinUpdatePackageDecisionProposals.swift`.
        """#)

        DocText(#"""
        TRFS specification (`tarwin/trfs/specification-source-contract`) — `package-owned/TrfsSpecificationSourceContract.swift`.
        """#)

        DocText(#"""
        Android window bridge (`tarwin/tvmm/android-window-bridge`) — `package-owned/TvmmAndroidWindowBridge.swift`.
        """#)

        DocText("Package-owned operator contracts").docHeading(2).tocID("catalogue-package-owned-operator-contracts")

        DocText(#"""
        ACPI embedded controller (`tarwin/drivers/acpi-ec/operator-contract`) — `package-owned/TarwinDriversAcpiEcOperatorContract.swift`.
        """#)

        DocText(#"""
        ACPI power devices (`tarwin/drivers/acpi-power/operator-contract`) — `package-owned/TarwinDriversAcpiPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        ACPI thermal zones and fans (`tarwin/drivers/acpi-thermal/operator-contract`) — `package-owned/TarwinDriversAcpiThermalOperatorContract.swift`.
        """#)

        DocText(#"""
        Adreno 740 GPU provider (`tarwin/drivers/adreno-gpu/operator-contract`) — `package-owned/TarwinDriversAdrenoGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        GPIO (`tarwin/drivers/gpio/operator-contract`) — `package-owned/TarwinDriversGpioOperatorContract.swift`.
        """#)

        DocText(#"""
        HID sensors (`tarwin/drivers/hid-sensors/operator-contract`) — `package-owned/TarwinDriversHidSensorsOperatorContract.swift`.
        """#)

        DocText(#"""
        DesignWareI2C (`tarwin/drivers/i2c-designware/operator-contract`) — `package-owned/TarwinDriversI2cDesignwareOperatorContract.swift`.
        """#)

        DocText(#"""
        I2CHID (`tarwin/drivers/i2c-hid/operator-contract`) — `package-owned/TarwinDriversI2cHidOperatorContract.swift`.
        """#)

        DocText(#"""
        HID input driver (`tarwin/drivers/input/operator-contract`) — `package-owned/TarwinDriversInputOperatorContract.swift`.
        """#)

        DocText(#"""
        mac-audio (`tarwin/drivers/mac-audio/operator-contract`) — `package-owned/TarwinDriversMacAudioOperatorContract.swift`.
        """#)

        DocText(#"""
        macOS MosaicDisplay output (`tarwin/drivers/mac-display/operator-contract`) — `package-owned/TarwinDriversMacDisplayOperatorContract.swift`.
        """#)

        DocText(#"""
        mac-hid / HostedDeviceWire (`tarwin/drivers/mac-hid/operator-contract`) — `package-owned/TarwinDriversMacHidOperatorContract.swift`.
        """#)

        DocText(#"""
        mac-power (`tarwin/drivers/mac-power/operator-contract`) — `package-owned/TarwinDriversMacPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        Hosted Metal GPU (`tarwin/drivers/metal-gpu/operator-contract`) — `package-owned/TarwinDriversMetalGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        NVMe block driver (`tarwin/drivers/nvme/operator-contract`) — `package-owned/TarwinDriversNvmeOperatorContract.swift`.
        """#)

        DocText(#"""
        Pin control (`tarwin/drivers/pinctrl/operator-contract`) — `package-owned/TarwinDriversPinctrlOperatorContract.swift`.
        """#)

        DocText(#"""
        Platform devices (`tarwin/drivers/platform/operator-contract`) — `package-owned/TarwinDriversPlatformOperatorContract.swift`.
        """#)

        DocText(#"""
        PS2Input (`tarwin/drivers/ps2/operator-contract`) — `package-owned/TarwinDriversPs2OperatorContract.swift`.
        """#)

        DocText(#"""
        Real-time clock drivers (`tarwin/drivers/rtc/operator-contract`) — `package-owned/TarwinDriversRtcOperatorContract.swift`.
        """#)

        DocText(#"""
        SCMI (`tarwin/drivers/scmi/operator-contract`) — `package-owned/TarwinDriversScmiOperatorContract.swift`.
        """#)

        DocText(#"""
        tvgpu guest driver (`tarwin/drivers/tvgpu/operator-contract`) — `package-owned/TarwinDriversTvgpuOperatorContract.swift`.
        """#)

        DocText(#"""
        UFS block driver (`tarwin/drivers/ufs/operator-contract`) — `package-owned/TarwinDriversUfsOperatorContract.swift`.
        """#)

        DocText(#"""
        usb-audio (`tarwin/drivers/usb-audio/operator-contract`) — `package-owned/TarwinDriversUsbAudioOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbBluetooth (`tarwin/drivers/usb-bluetooth/operator-contract`) — `package-owned/TarwinDriversUsbBluetoothOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbCcid (`tarwin/drivers/usb-ccid/operator-contract`) — `package-owned/TarwinDriversUsbCcidOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbDfu (`tarwin/drivers/usb-dfu/operator-contract`) — `package-owned/TarwinDriversUsbDfuOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbNetwork (`tarwin/drivers/usb-net/operator-contract`) — `package-owned/TarwinDriversUsbNetOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbPrinter (`tarwin/drivers/usb-printer/operator-contract`) — `package-owned/TarwinDriversUsbPrinterOperatorContract.swift`.
        """#)

        DocText(#"""
        UsbSerial (`tarwin/drivers/usb-serial/operator-contract`) — `package-owned/TarwinDriversUsbSerialOperatorContract.swift`.
        """#)

        DocText(#"""
        USB mass storage (`tarwin/drivers/usb-storage/operator-contract`) — `package-owned/TarwinDriversUsbStorageOperatorContract.swift`.
        """#)

        DocText(#"""
        USB Type-C (`tarwin/drivers/usb-typec/operator-contract`) — `package-owned/TarwinDriversUsbTypecOperatorContract.swift`.
        """#)

        DocText(#"""
        usb-video (`tarwin/drivers/usb-video/operator-contract`) — `package-owned/TarwinDriversUsbVideoOperatorContract.swift`.
        """#)

        DocText(#"""
        USB host: xHCI and the USB core (`tarwin/drivers/usb/operator-contract`) — `package-owned/TarwinDriversUsbOperatorContract.swift`.
        """#)

        DocText(#"""
        USB4 and Thunderbolt routers (`tarwin/drivers/usb4/operator-contract`) — `package-owned/TarwinDriversUsb4OperatorContract.swift`.
        """#)

        DocText(#"""
        virtio guest driver (`tarwin/drivers/virtio/operator-contract`) — `package-owned/TarwinDriversVirtioOperatorContract.swift`.
        """#)

        DocText(#"""
        LibTessera on Tarwin (`tarwin/libtessera/operator-contract`) — `package-owned/TarwinLibtesseraOperatorContract.swift`.
        """#)

        DocText(#"""
        Hosted layer zero (`tarwin/arch-hosted/operator-contract`) — `package-owned/TarwinArchHostedOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-block (`tarwin/block/operator-contract`) — `package-owned/TarwinBlockOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-block/kernel-ports — TarwinBlockKernel (`tarwin/block/kernel-ports/operator-contract`) — `package-owned/TarwinBlockKernelPortsOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-block/qos — TarwinBlockQos (`tarwin/block/qos/operator-contract`) — `package-owned/TarwinBlockQosOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-block/qos/kernel — TarwinBlockQosKernel (`tarwin/block/qos/kernel/operator-contract`) — `package-owned/TarwinBlockQosKernelOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-block/qos/lifecycle-consumer — TarwinBlockQosLifecycle (`tarwin/block/qos/lifecycle-consumer/operator-contract`) — `package-owned/TarwinBlockQosLifecycleConsumerOperatorContract.swift`.
        """#)

        DocText(#"""
        Tarwin device mechanisms (26.11.1) (`tarwin/device/operator-contract`) — `package-owned/TarwinDeviceOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-device/device-memory (`tarwin/device/device-memory/operator-contract`) — `package-owned/TarwinDeviceDeviceMemoryOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-device/restart-paths (`tarwin/device/restart-paths/operator-contract`) — `package-owned/TarwinDeviceRestartPathsOperatorContract.swift`.
        """#)

        DocText(#"""
        TarwinDeviceRestart (`tarwin/device/restart/operator-contract`) — `package-owned/TarwinDeviceRestartOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-gpu (`tarwin/gpu/operator-contract`) — `package-owned/TarwinGpuOperatorContract.swift`.
        """#)

        DocText(#"""
        kmetal-driver (`tarwin/gpu/kmetal-driver/operator-contract`) — `package-owned/TarwinGpuKmetalDriverOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-ipc (`tarwin/ipc/operator-contract`) — `package-owned/TarwinIpcOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-ipc/ring-memory (`tarwin/ipc/ring-memory/operator-contract`) — `package-owned/TarwinIpcRingMemoryOperatorContract.swift`.
        """#)

        DocText(#"""
        Stage-0 QEMU verification (`tarwin/loader/w0/operator-contract`) — `package-owned/TarwinLoaderW0OperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-net (`tarwin/net/operator-contract`) — `package-owned/TarwinNetOperatorContract.swift`.
        """#)

        DocText(#"""
        tarwin-power (`tarwin/power/operator-contract`) — `package-owned/TarwinPowerOperatorContract.swift`.
        """#)

        DocText(#"""
        Tarwin random (`tarwin/security/random/operator-contract`) — `package-owned/TarwinSecurityRandomOperatorContract.swift`.
        """#)

        DocText(#"""
        Hosted task command protocol, version 3 (`tarwin/task/operator-contract`) — `package-owned/TarwinTaskOperatorContract.swift`.
        """#)

        DocText(#"""
        trfs (`tarwin/trfs/operator-contract`) — `package-owned/TarwinTrfsOperatorContract.swift`.
        """#)

        DocText(#"""
        TRFS external-reference tests (`tarwin/trfs/external-reference/operator-contract`) — `package-owned/TarwinTrfsExternalReferenceOperatorContract.swift`.
        """#)

        DocText(#"""
        TRFS journal (`tarwin/trfs/journal/operator-contract`) — `package-owned/TarwinTrfsJournalOperatorContract.swift`.
        """#)

        DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

        DocText(#"""
        This ledger tracks every markdown source of Tarwin documentation and its DocKit conversion state. States: `converted` means the page exists in this tree with the source's full content; `pending` means the source is not yet converted. At this ledger revision the strict DocKit pipeline renders the complete converted tree end-to-end with zero diagnostics, so the render precondition for deleting markdown originals is satisfied; their actual deletion remains a separate coordinated migration outside this documentation shard. The validation, boot-validation, release-packaging, package-owned operator, architecture, wire-format and decision-source conversions use the line-preserving audit contract recorded at `tarwin/validation/conversion-integrity`; at this ledger revision that map itself carries all 119 source/page pairs, 19,664 ordered nonheading content lines, 119 exact first-heading page titles and 349 typed lower-level headings, and every pair satisfies the contract. The strict pipeline run behind this revision processed 3,532 page units with zero diagnostics.
        """#)

        DocText(#"""
        The audit contract is executable through the Swift host tool in `validation/verification`. `verify-tarwin-documentation-index` rechecks every source/page event stream, the per-source and aggregate counts above, the completeness of this markdown inventory, the non-decision page catalogue and the additive decision-shard counts. A documentation lane that lands or renames a page without updating this catalogue, or that edits a markdown source without moving its conversion and counts in the same request, fails that audit rather than relying on later manual reconciliation.
        """#)

        DocText(#"""
        `docs/README.md` — converted into this index page, `tarwin`. Conversion note: the first heading is the page title, `Status discipline` is a typed DocKit heading, and every remaining nonblank source line is preserved contiguously and in order in DocKit markdown nodes, including the original markdown links and line wrapping. A separate conversion note after the complete source explains how the linked package-owned contracts are represented in this tree; no source statement is intentionally dropped.
        """#)

        DocText(#"""
        `docs/validation.md` — converted to `validation/ValidationGuide.swift` as page `tarwin/validation`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including tables, links, bullets and command blocks.
        """#)

        DocText(#"""
        `conformance/README.md` — converted to `validation/AcceptanceConformance.swift` as page `tarwin/validation/acceptance`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the v6 receipt, reference-evidence, performance-health and machine-readable row contracts.
        """#)

        DocText(#"""
        `conformance/fuzz/README.md` — converted to `validation/MalformedInputHarnesses.swift` as page `tarwin/validation/malformed-input-harnesses`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the large target, surface, package and oracle tables.
        """#)

        DocText(#"""
        `conformance/guest/README.md` — converted to `validation/ConformanceGuest.swift` as page `tarwin/validation/conformance-guest`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including nested suite detail and tables.
        """#)

        DocText(#"""
        `conformance/hosted-e2e/README.md` — converted to `validation/HostedIOAcceptance.swift` as page `tarwin/validation/hosted-io-acceptance`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes.
        """#)

        DocText(#"""
        `conformance/scale/README.md` — converted to `validation/MassiveScaleConformance.swift` as page `tarwin/validation/massive-scale-conformance`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the sustained-population table.
        """#)

        DocText(#"""
        `conformance/tarwind-hosted/README.md` — converted to `validation/HostedCompositionChecks.swift` as page `tarwin/validation/hosted-composition-checks`. Conversion note: the first heading is the page title and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the hosted-case/suite table and hosted-evidence warning.
        """#)

        DocText(#"""
        `tarwin-arch-hosted/conformance/README.md` — converted to `validation/HostedConformanceExecution.swift` as page `tarwin/validation/hosted-conformance-execution`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including runner commands, capture formats, outcome tables and machine requirements.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — converted to `package-owned/EndToEndBootValidation.swift` as page `tarwin/boot/end-to-end-validation`. Conversion note: the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including the stages table, numbered and nested lists and command examples. The generated boundary ledger `boundaries.tsv` remains harness data outside the documentation conversion.
        """#)

        DocText(#"""
        `packaging/README.md` — converted to `package-owned/ReleasePackaging.swift` as page `tarwin/release-packaging`. The landed `packaging` shard also provides subsystem-oriented navigation at `tarwin/packaging`, `tarwin/packaging/mirror-distribution`, `tarwin/packaging/release-artifacts` and `tarwin/packaging/operations`; those pages are additive navigation and context, not a reason to drop or compress the exact package-owned conversion. Conversion note: in the exact operator conversion the first heading is the page title, lower-level headings are typed DocKit headings, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including command blocks, bullets and the complete library inventory.
        """#)

        DocText("Package-owned validation probe conversions").docHeading(2).tocID("conversion-package-owned-validation")

        DocText(#"""
        `drivers/virtio/tests/GuestController/README.md` — converted to `package-owned/VirtioGuestControllerValidation.swift` as page `tarwin/validation/virtio-guest-controller`.
        `tarboot/tests/AArch64TransferProbe/README.md` — converted to `package-owned/AArch64TransferProbeValidation.swift` as page `tarwin/validation/aarch64-transfer-probe`.
        `tarboot/tests/FirmwareProbe/README.md` — converted to `package-owned/FirmwareProbeValidation.swift` as page `tarwin/validation/uefi-firmware-interop`.
        `tarboot/tests/RV64TransferProbe/README.md` — converted to `package-owned/RV64TransferProbeValidation.swift` as page `tarwin/validation/rv64-transfer-probe`.
        `tarboot/tests/VHEProbe/README.md` — converted to `package-owned/VHEProbeValidation.swift` as page `tarwin/validation/vhe-host-exception-probe`.
        `tarboot/tests/X64TransferProbe/README.md` — converted to `package-owned/X64TransferProbeValidation.swift` as page `tarwin/validation/x64-transfer-probe`.
        `tarwin-block/hosted/tarwin-block-hosted/README.md` — converted to `package-owned/HostedBlockDeviceValidation.swift` as page `tarwin/validation/hosted-block-device`.
        `tarwin-hv/tests/ArmStageTwoProbe/README.md` — converted to `package-owned/ArmStageTwoProbeValidation.swift` as page `tarwin/validation/aarch64-stage-two-execution`.
        `tarwin-hv/tests/StageTwoHarness/README.md` — converted to `package-owned/StageTwoHarnessValidation.swift` as page `tarwin/validation/stage-two-translation-diagnostics`.
        `tarwin-hv/tests/VMXMachine/README.md` — converted to `package-owned/VMXMachineValidation.swift` as page `tarwin/validation/vmx-machine-monitor`.
        `tarwin-loader/hosted/README.md` — converted to `package-owned/HostedImageLoadingValidation.swift` as page `tarwin/validation/hosted-image-loading`.
        `tarwin-loader/tests/LoaderExecutionProbe/README.md` — converted to `package-owned/LoaderExecutionProbeValidation.swift` as page `tarwin/validation/loader-execution-probe`.
        `tarwin-loader/SIGN-FIXTURE.md` — converted to `package-owned/SignFixtureValidation.swift` as page `tarwin/validation/qemu-signing-fixture`.
        `tarwin-mm/hosted/README.md` — converted to `package-owned/HostedTarwinMemoryValidation.swift` as page `tarwin/validation/hosted-memory`.
        `tarwin-net/hosted/tarwin-net-hosted/README.md` — converted to `package-owned/HostedNetworkValidation.swift` as page `tarwin/validation/hosted-network-endpoints`.
        `tarwin-net/AUDIT.md` — converted to `package-owned/TarwinNetAuditValidation.swift` as page `tarwin/validation/net-adversarial-audit`.
        `tarwin-probe/tests/NativeHitProbe/README.md` — converted to `package-owned/NativeHitProbeValidation.swift` as page `tarwin/validation/native-hit-probe`.
        `tarwin-security/tests/SecurityExecutionProbe/README.md` — converted to `package-owned/SecurityExecutionProbeValidation.swift` as page `tarwin/validation/security-execution-probe`.
        `tarwin-security/tests/SpeculationExecutionProbe/README.md` — converted to `package-owned/SpeculationExecutionProbeValidation.swift` as page `tarwin/validation/speculation-execution-probe`.
        `tarwin-syscall/hosted/README.md` — converted to `package-owned/HostedGateProtocolValidation.swift` as page `tarwin/validation/hosted-gate-protocol`.
        `tarwin-syscall/tests/ExecutionProbe/README.md` — converted to `package-owned/ExecutionProbeValidation.swift` as page `tarwin/validation/execution-code-firmware-guest`.
        `tarwin-syscall/tests/UserTrapProbe/README.md` — converted to `package-owned/UserTrapProbeValidation.swift` as page `tarwin/validation/user-trap-probe`.
        `trfs/hosted/trfs-hosted/README.md` — converted to `package-owned/HostedTRFSValidation.swift` as page `tarwin/validation/hosted-trfs-mount-shared-folders`.
        `trfs/tests/GuestIO/README.md` — converted to `package-owned/GuestIOValidation.swift` as page `tarwin/validation/debug-guest-storage-check`.

        Conversion note for this probe and hosted-harness group: first markdown headings are represented exactly by page titles, lower-level headings are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. Tables, command blocks, links, bullets, indentation and limitation statements therefore remain source text rather than summaries.
        """#)

        DocText("Additional package-owned operator conversions").docHeading(2).tocID("conversion-additional-package-owned-operator")

        DocText(#"""
        `tarboot/soc/README.md` — converted to `package-owned/SoCChainOperatorContract.swift` as page `tarwin/boot/soc-chain-operator-contract`. The landed `tarboot` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarboot/uefi/README.md` — converted to `package-owned/UEFIChainOperatorContract.swift` as page `tarwin/boot/uefi-chain-operator-contract`. The landed `tarboot` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarwin-update/README.md` — converted to `package-owned/UpdateOperatorContract.swift` as page `tarwin/update/operator-contract`. The landed `tarwin-update` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `kcore/PLATFORM.md` — converted to `package-owned/PlatformImplementationStatus.swift` as page `tarwin/validation/platform-implementation-status`.
        """#)

        DocText(#"""
        `tarwin-image/README.md` — converted to `package-owned/ImageOperatorContract.swift` as page `tarwin/image/operator-contract`. The landed `tarwin-image` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        `tarwin-panic/README.md` — converted to `package-owned/PanicRecoveryOperatorContract.swift` as page `tarwin/panic/operator-contract`. The landed `tarwin-panic` shard remains additive subsystem navigation; this package-owned page is the exact line-preserving conversion.
        """#)

        DocText(#"""
        Conversion note for these six operator contracts: the first markdown heading is represented exactly by each page title, lower-level markdown headings outside fenced code become typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes, including file inventory tables, command blocks, validation equipment requirements, embedded-compile boundaries, evidence exclusions and QEMU probe limitations.
        """#)

        DocText("Remaining package-owned operator README conversions").docHeading(2).tocID("conversion-package-owned-operator-readmes")

        DocText(#"""
        `drivers/acpi-ec/README.md` — converted to `package-owned/TarwinDriversAcpiEcOperatorContract.swift` as page `tarwin/drivers/acpi-ec/operator-contract`.
        `drivers/acpi-power/README.md` — converted to `package-owned/TarwinDriversAcpiPowerOperatorContract.swift` as page `tarwin/drivers/acpi-power/operator-contract`.
        `drivers/acpi-thermal/README.md` — converted to `package-owned/TarwinDriversAcpiThermalOperatorContract.swift` as page `tarwin/drivers/acpi-thermal/operator-contract`.
        `drivers/adreno-gpu/README.md` — converted to `package-owned/TarwinDriversAdrenoGpuOperatorContract.swift` as page `tarwin/drivers/adreno-gpu/operator-contract`.
        `drivers/gpio/README.md` — converted to `package-owned/TarwinDriversGpioOperatorContract.swift` as page `tarwin/drivers/gpio/operator-contract`.
        `drivers/hid-sensors/README.md` — converted to `package-owned/TarwinDriversHidSensorsOperatorContract.swift` as page `tarwin/drivers/hid-sensors/operator-contract`.
        `drivers/i2c-designware/README.md` — converted to `package-owned/TarwinDriversI2cDesignwareOperatorContract.swift` as page `tarwin/drivers/i2c-designware/operator-contract`.
        `drivers/i2c-hid/README.md` — converted to `package-owned/TarwinDriversI2cHidOperatorContract.swift` as page `tarwin/drivers/i2c-hid/operator-contract`.
        `drivers/input/README.md` — converted to `package-owned/TarwinDriversInputOperatorContract.swift` as page `tarwin/drivers/input/operator-contract`.
        `drivers/mac-audio/README.md` — converted to `package-owned/TarwinDriversMacAudioOperatorContract.swift` as page `tarwin/drivers/mac-audio/operator-contract`.
        `drivers/mac-display/README.md` — converted to `package-owned/TarwinDriversMacDisplayOperatorContract.swift` as page `tarwin/drivers/mac-display/operator-contract`.
        `drivers/mac-hid/README.md` — converted to `package-owned/TarwinDriversMacHidOperatorContract.swift` as page `tarwin/drivers/mac-hid/operator-contract`.
        `drivers/mac-power/README.md` — converted to `package-owned/TarwinDriversMacPowerOperatorContract.swift` as page `tarwin/drivers/mac-power/operator-contract`.
        `drivers/metal-gpu/README.md` — converted to `package-owned/TarwinDriversMetalGpuOperatorContract.swift` as page `tarwin/drivers/metal-gpu/operator-contract`.
        `drivers/nvme/README.md` — converted to `package-owned/TarwinDriversNvmeOperatorContract.swift` as page `tarwin/drivers/nvme/operator-contract`.
        `drivers/pinctrl/README.md` — converted to `package-owned/TarwinDriversPinctrlOperatorContract.swift` as page `tarwin/drivers/pinctrl/operator-contract`.
        `drivers/platform/README.md` — converted to `package-owned/TarwinDriversPlatformOperatorContract.swift` as page `tarwin/drivers/platform/operator-contract`.
        `drivers/ps2/README.md` — converted to `package-owned/TarwinDriversPs2OperatorContract.swift` as page `tarwin/drivers/ps2/operator-contract`.
        `drivers/rtc/README.md` — converted to `package-owned/TarwinDriversRtcOperatorContract.swift` as page `tarwin/drivers/rtc/operator-contract`.
        `drivers/scmi/README.md` — converted to `package-owned/TarwinDriversScmiOperatorContract.swift` as page `tarwin/drivers/scmi/operator-contract`.
        `drivers/tvgpu/README.md` — converted to `package-owned/TarwinDriversTvgpuOperatorContract.swift` as page `tarwin/drivers/tvgpu/operator-contract`.
        `drivers/ufs/README.md` — converted to `package-owned/TarwinDriversUfsOperatorContract.swift` as page `tarwin/drivers/ufs/operator-contract`.
        `drivers/usb-audio/README.md` — converted to `package-owned/TarwinDriversUsbAudioOperatorContract.swift` as page `tarwin/drivers/usb-audio/operator-contract`.
        `drivers/usb-bluetooth/README.md` — converted to `package-owned/TarwinDriversUsbBluetoothOperatorContract.swift` as page `tarwin/drivers/usb-bluetooth/operator-contract`.
        `drivers/usb-ccid/README.md` — converted to `package-owned/TarwinDriversUsbCcidOperatorContract.swift` as page `tarwin/drivers/usb-ccid/operator-contract`.
        `drivers/usb-dfu/README.md` — converted to `package-owned/TarwinDriversUsbDfuOperatorContract.swift` as page `tarwin/drivers/usb-dfu/operator-contract`.
        `drivers/usb-net/README.md` — converted to `package-owned/TarwinDriversUsbNetOperatorContract.swift` as page `tarwin/drivers/usb-net/operator-contract`.
        `drivers/usb-printer/README.md` — converted to `package-owned/TarwinDriversUsbPrinterOperatorContract.swift` as page `tarwin/drivers/usb-printer/operator-contract`.
        `drivers/usb-serial/README.md` — converted to `package-owned/TarwinDriversUsbSerialOperatorContract.swift` as page `tarwin/drivers/usb-serial/operator-contract`.
        `drivers/usb-storage/README.md` — converted to `package-owned/TarwinDriversUsbStorageOperatorContract.swift` as page `tarwin/drivers/usb-storage/operator-contract`.
        `drivers/usb-typec/README.md` — converted to `package-owned/TarwinDriversUsbTypecOperatorContract.swift` as page `tarwin/drivers/usb-typec/operator-contract`.
        `drivers/usb-video/README.md` — converted to `package-owned/TarwinDriversUsbVideoOperatorContract.swift` as page `tarwin/drivers/usb-video/operator-contract`.
        `drivers/usb/README.md` — converted to `package-owned/TarwinDriversUsbOperatorContract.swift` as page `tarwin/drivers/usb/operator-contract`.
        `drivers/usb4/README.md` — converted to `package-owned/TarwinDriversUsb4OperatorContract.swift` as page `tarwin/drivers/usb4/operator-contract`.
        `drivers/virtio/README.md` — converted to `package-owned/TarwinDriversVirtioOperatorContract.swift` as page `tarwin/drivers/virtio/operator-contract`.
        `libtessera/README.md` — converted to `package-owned/TarwinLibtesseraOperatorContract.swift` as page `tarwin/libtessera/operator-contract`.
        `tarwin-arch-hosted/README.md` — converted to `package-owned/TarwinArchHostedOperatorContract.swift` as page `tarwin/arch-hosted/operator-contract`.
        `tarwin-block/README.md` — converted to `package-owned/TarwinBlockOperatorContract.swift` as page `tarwin/block/operator-contract`.
        `tarwin-block/kernel-ports/README.md` — converted to `package-owned/TarwinBlockKernelPortsOperatorContract.swift` as page `tarwin/block/kernel-ports/operator-contract`.
        `tarwin-block/qos/README.md` — converted to `package-owned/TarwinBlockQosOperatorContract.swift` as page `tarwin/block/qos/operator-contract`.
        `tarwin-block/qos/kernel/README.md` — converted to `package-owned/TarwinBlockQosKernelOperatorContract.swift` as page `tarwin/block/qos/kernel/operator-contract`.
        `tarwin-block/qos/lifecycle-consumer/README.md` — converted to `package-owned/TarwinBlockQosLifecycleConsumerOperatorContract.swift` as page `tarwin/block/qos/lifecycle-consumer/operator-contract`.
        `tarwin-device/README.md` — converted to `package-owned/TarwinDeviceOperatorContract.swift` as page `tarwin/device/operator-contract`.
        `tarwin-device/device-memory/README.md` — converted to `package-owned/TarwinDeviceDeviceMemoryOperatorContract.swift` as page `tarwin/device/device-memory/operator-contract`.
        `tarwin-device/restart-paths/README.md` — converted to `package-owned/TarwinDeviceRestartPathsOperatorContract.swift` as page `tarwin/device/restart-paths/operator-contract`.
        `tarwin-device/restart/README.md` — converted to `package-owned/TarwinDeviceRestartOperatorContract.swift` as page `tarwin/device/restart/operator-contract`.
        `tarwin-gpu/README.md` — converted to `package-owned/TarwinGpuOperatorContract.swift` as page `tarwin/gpu/operator-contract`.
        `tarwin-gpu/kmetal-driver/README.md` — converted to `package-owned/TarwinGpuKmetalDriverOperatorContract.swift` as page `tarwin/gpu/kmetal-driver/operator-contract`.
        `tarwin-ipc/README.md` — converted to `package-owned/TarwinIpcOperatorContract.swift` as page `tarwin/ipc/operator-contract`.
        `tarwin-ipc/ring-memory/README.md` — converted to `package-owned/TarwinIpcRingMemoryOperatorContract.swift` as page `tarwin/ipc/ring-memory/operator-contract`.
        `tarwin-loader/w0/README.md` — converted to `package-owned/TarwinLoaderW0OperatorContract.swift` as page `tarwin/loader/w0/operator-contract`.
        `tarwin-net/README.md` — converted to `package-owned/TarwinNetOperatorContract.swift` as page `tarwin/net/operator-contract`.
        `tarwin-power/README.md` — converted to `package-owned/TarwinPowerOperatorContract.swift` as page `tarwin/power/operator-contract`.
        `tarwin-security/random/README.md` — converted to `package-owned/TarwinSecurityRandomOperatorContract.swift` as page `tarwin/security/random/operator-contract`.
        `tarwin-task/README.md` — converted to `package-owned/TarwinTaskOperatorContract.swift` as page `tarwin/task/operator-contract`.
        `trfs/README.md` — converted to `package-owned/TarwinTrfsOperatorContract.swift` as page `tarwin/trfs/operator-contract`.
        `trfs/external-reference/README.md` — converted to `package-owned/TarwinTrfsExternalReferenceOperatorContract.swift` as page `tarwin/trfs/external-reference/operator-contract`.
        `trfs/journal/README.md` — converted to `package-owned/TarwinTrfsJournalOperatorContract.swift` as page `tarwin/trfs/journal/operator-contract`.


        Conversion note for this operator-contract group: first markdown headings are represented exactly by page titles, lower-level headings outside fenced code are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. File inventories, architecture boundaries, validation commands, performance caveats, host-equipment requirements and unimplemented-surface statements therefore remain source text rather than summaries.
        """#)

        DocText("Package-owned architecture, wire and decision-source conversions").docHeading(2).tocID("conversion-package-owned-source-contracts")

        DocText(#"""
        `TARWIN-CHANGES.md` — converted to `package-owned/TarwinChangeHistory.swift` as page `tarwin/changes`.
        `tarwin-boot/decisions.md` — converted to `package-owned/TarwinBootPackageDecisionProposals.swift` as page `tarwin/boot/package-decision-proposals`.
        `tarwin-gpu/MosaicDisplay.md` — converted to `package-owned/MosaicDisplayParavirtualPresentation.swift` as page `tarwin/gpu/mosaic-display-paravirtual-presentation`.
        `tarwin-loader/IMAGE-WIRE.md` — converted to `package-owned/NativeImageWireSourceContract.swift` as page `tarwin/loader/native-image-wire-source-contract`.
        `tarwin-loader/INTEGRITY.md` — converted to `package-owned/ExecutablePageIntegritySourceContract.swift` as page `tarwin/loader/executable-page-integrity-source-contract`.
        `tarwin-net/COMPOSITION.md` — converted to `package-owned/TarwinNetCompositionLayerSourceContract.swift` as page `tarwin/net/composition-layer-source-contract`.
        `tarwin-net/WORKER.md` — converted to `package-owned/TarwinNetWorkerCompositionSourceContract.swift` as page `tarwin/net/worker-composition-source-contract`.
        `tarwin-object/decisions.md` — converted to `package-owned/TarwinObjectPackageDecisionProposals.swift` as page `tarwin/object/package-decision-proposals`.
        `tarwin-panic/decisions.md` — converted to `package-owned/TarwinPanicPackageDecisionProposals.swift` as page `tarwin/panic/package-decision-proposals`.
        `tarwin-power/decisions.md` — converted to `package-owned/TarwinPowerPackageDecisionProposals.swift` as page `tarwin/power/package-decision-proposals`.
        `tarwin-probe/decisions.md` — converted to `package-owned/TarwinProbePackageDecisionProposals.swift` as page `tarwin/probe/package-decision-proposals`.
        `tarwin-security/decisions.md` — converted to `package-owned/TarwinSecurityPackageDecisionProposals.swift` as page `tarwin/security/package-decision-proposals`.
        `tarwin-sync/decisions.md` — converted to `package-owned/TarwinSyncPackageDecisionProposals.swift` as page `tarwin/sync/package-decision-proposals`.
        `tarwin-syscall/decisions.md` — converted to `package-owned/TarwinSyscallPackageDecisionProposals.swift` as page `tarwin/syscall/package-decision-proposals`.
        `tarwin-task/decisions.md` — converted to `package-owned/TarwinTaskPackageDecisionProposals.swift` as page `tarwin/task/package-decision-proposals`.
        `tarwin-time/decisions.md` — converted to `package-owned/TarwinTimePackageDecisionProposals.swift` as page `tarwin/time/package-decision-proposals`.
        `tarwin-trace/decisions.md` — converted to `package-owned/TarwinTracePackageDecisionProposals.swift` as page `tarwin/trace/package-decision-proposals`.
        `tarwin-update/decisions.md` — converted to `package-owned/TarwinUpdatePackageDecisionProposals.swift` as page `tarwin/update/package-decision-proposals`.
        `trfs/TRFS.md` — converted to `package-owned/TrfsSpecificationSourceContract.swift` as page `tarwin/trfs/specification-source-contract`.
        `tvmm/ANDROID.md` — converted to `package-owned/TvmmAndroidWindowBridge.swift` as page `tarwin/tvmm/android-window-bridge`.

        Conversion note for this package-owned source-contract group: first markdown headings are represented exactly by page titles, lower-level headings outside fenced code are typed DocKit headings with stable anchors, and every remaining nonblank source line is preserved in order in DocKit markdown nodes. Release-history detail, proposed-decision records, wire-format tables, object ownership rules, composition sequencing, embedded command blocks, status caveats and platform limitations therefore remain source text rather than summaries.
        """#)

        DocText(#"""
        `docs/coverage.md` — converted into the `coverage` shard. `CoverageLedger.swift` carries the opening ledger, `EvidenceAndOpenGates.swift` the closing evidence caveats and open gates, and the sequence shards carry the intermediate requirement-by-requirement rows contiguously through the source file; tables and source links remain flattened under the current DocKit core surface.
        """#)

        DocText(#"""
        `docs/decisions.md` — converted into the `decisions` shard. `TarwinImplementationDecisionLedger.swift` and `TesseraImplementationDecisionLog.swift` carry the ledger context and conversion shape; every row is an additive page below an identifier-prefix shard so later ledger additions do not rewrite a monolithic index.
        """#)

        DocText(#"""
        `docs/spec-audit.md` — in progress. The foundation and systems shards cover the normative ledger sections §1–§35; the historical fold narrative before the ledger and the trailing boundary-protocol, specification-correction and open-question appendices are not yet fully represented in the shard, so the source is not marked converted.
        """#)

        DocText("Unreconciled package-owned markdown inventory").docHeading(2).tocID("unreconciled-package-owned-markdown")

        DocText(#"""
        At this ledger revision the package-owned unreconciled inventory is empty. Every markdown source formerly listed here now has an exact full-fidelity conversion entry above. This does not mark `docs/spec-audit.md` converted: that central audit source remains in progress for the historical fold narrative and trailing appendices named in its own ledger entry. If a new markdown document appears beside a Tarwin package, it belongs in this inventory until the conversion owner proves and records the exact page or pages in the same request.
        """#)
    }
}
