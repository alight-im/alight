import DocKit

/// Root index of the Tarwin DocKit documentation tree and the ledger of the
/// markdown-to-DocKit conversion itself.
///
/// Every page under `tessera-packages/tarwin/documentation` is a `@DocPage`
/// Swift file, one file per page, sharded into one folder per subsystem so
/// parallel lanes produce disjoint Cairn merges. The strict DocKit pipeline
/// has rendered this tree's page content end-to-end, so the render gate no
/// longer blocks retirement of the original markdown; deletion is still a separate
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

        // tarwin-operator-conversion-source-end

        DocText(#"""
        Conversion note: the source index above is contiguous and exactly as written. In this DocKit tree the linked end-to-end boot validation and release-packaging contracts are additionally represented by the full-fidelity pages listed below; `boundaries.tsv` remains generated harness data rather than documentation content.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        This catalogue is the central integration point for Tarwin DocKit pages landed in the shared documentation tree. It is grouped by shard so subsystem lanes can land independently without the index losing a page. Every individual catalogue row is typed `DocLink` navigation whose destination is the page it names while retaining the exact page title, visible DocKit path and source-file provenance in its text; the executable index audit rejects drift between the visible path and the typed destination. Decision rows are represented by their additive shard structure because a row-by-row copy would duplicate the multi-thousand-row decision ledger rather than add navigation.
        """#)

        DocText(#"""
        Catalogue completeness at this ledger revision: all 482 other non-decision DocKit page files under `tessera-packages/tarwin/documentation` are named below, as are the 4 root decision-ledger pages and the 49 additive decision shard gateway pages. The additive decision inventory matches the tree exactly at those 49 prefix shards carrying 3,100 row pages. A newly landed page is integrated only when its exact `@DocPage` title, DocKit path and file path appear here or, for a decision row, when its prefix shard count moves in the same request. Catalogue presence is navigation rather than conversion proof: a subsystem page does not move its markdown source out of the unreconciled inventory unless the conversion ledger records the exact full-fidelity correspondence.
        """#)

        DocText("Coverage ledger").docHeading(2).tocID("catalogue-coverage")

        DocLink(title: "Tarwin 26.11.1 coverage (`tarwin/coverage`) — `coverage/CoverageLedger.swift`.", destination: "doc:tarwin/coverage")

        DocLink(title: "Tarwin coverage conversion integrity (`tarwin/coverage/conversion-integrity`) — `coverage/ConversionIntegrity.swift`.", destination: "doc:tarwin/coverage/conversion-integrity")

        DocLink(title: "Tarwin coverage source fidelity audit (`tarwin/coverage/source-fidelity-audit`) — `coverage/SourceFidelityAudit.swift`.", destination: "doc:tarwin/coverage/source-fidelity-audit")

        DocLink(title: "Tarwin evidence, open gates and test repetition (`tarwin/coverage/evidence-open-gates`) — `coverage/EvidenceAndOpenGates.swift`.", destination: "doc:tarwin/coverage/evidence-open-gates")

        DocLink(title: "Tarwin coverage evidence classes (`tarwin/coverage/evidence-classes`) — `coverage/EvidenceClasses.swift`.", destination: "doc:tarwin/coverage/evidence-classes")

        DocLink(title: "Tarwin coverage sequences 17489–17542 (`tarwin/coverage/sequences-17489-17542`) — `coverage/Sequence17489To17542.swift`.", destination: "doc:tarwin/coverage/sequences-17489-17542")

        DocLink(title: "Tarwin coverage sequences 17543–17592 (`tarwin/coverage/sequences-17543-17592`) — `coverage/Sequence17543To17592.swift`.", destination: "doc:tarwin/coverage/sequences-17543-17592")

        DocLink(title: "Tarwin coverage sequences 17593–17644 (`tarwin/coverage/sequences-17593-17644`) — `coverage/Sequence17593To17644.swift`.", destination: "doc:tarwin/coverage/sequences-17593-17644")

        DocLink(title: "Tarwin coverage sequences 17645–17696 (`tarwin/coverage/sequences-17645-17696`) — `coverage/Sequence17645To17696.swift`.", destination: "doc:tarwin/coverage/sequences-17645-17696")

        DocLink(title: "Tarwin coverage sequences 17697–17815 (`tarwin/coverage/sequences-17697-17815`) — `coverage/Sequence17697To17815.swift`.", destination: "doc:tarwin/coverage/sequences-17697-17815")

        DocLink(title: "Tarwin coverage sequences 17816–17836 (`tarwin/coverage/sequences-17816-17836`) — `coverage/Sequence17816To17836.swift`.", destination: "doc:tarwin/coverage/sequences-17816-17836")

        DocLink(title: "Tarwin coverage sequences 17837–17864 (`tarwin/coverage/sequences-17837-17864`) — `coverage/Sequence17837To17864.swift`.", destination: "doc:tarwin/coverage/sequences-17837-17864")

        DocLink(title: "Tarwin coverage sequences 17865–17879 (`tarwin/coverage/sequences-17865-17879`) — `coverage/Sequence17865To17879.swift`.", destination: "doc:tarwin/coverage/sequences-17865-17879")

        DocLink(title: "Tarwin coverage sequences 17880–17899 (`tarwin/coverage/sequences-17880-17899`) — `coverage/Sequence17880To17899.swift`.", destination: "doc:tarwin/coverage/sequences-17880-17899")

        DocLink(title: "Tarwin coverage sequences 17900–17942 (`tarwin/coverage/sequences-17900-17942`) — `coverage/Sequence17900To17942.swift`.", destination: "doc:tarwin/coverage/sequences-17900-17942")

        DocLink(title: "Tarwin coverage sequences 17943–17965 (`tarwin/coverage/sequences-17943-17965`) — `coverage/Sequence17943To17965.swift`.", destination: "doc:tarwin/coverage/sequences-17943-17965")

        DocLink(title: "Tarwin coverage sequences 17966–17985 (`tarwin/coverage/sequences-17966-17985`) — `coverage/Sequence17966To17985.swift`.", destination: "doc:tarwin/coverage/sequences-17966-17985")

        DocLink(title: "Tarwin coverage sequences 17986–18014 (`tarwin/coverage/sequences-17986-18014`) — `coverage/Sequence17986To18014.swift`.", destination: "doc:tarwin/coverage/sequences-17986-18014")

        DocLink(title: "Tarwin coverage sequences 18015–18031 (`tarwin/coverage/sequences-18015-18031`) — `coverage/Sequence18015To18031.swift`.", destination: "doc:tarwin/coverage/sequences-18015-18031")

        DocLink(title: "Tarwin coverage sequences 18032–18101 (`tarwin/coverage/sequences-18032-18101`) — `coverage/Sequence18032To18101.swift`.", destination: "doc:tarwin/coverage/sequences-18032-18101")

        DocLink(title: "Tarwin coverage sequences 18102–18264 (`tarwin/coverage/sequences-18102-18264`) — `coverage/Sequence18102To18264.swift`.", destination: "doc:tarwin/coverage/sequences-18102-18264")

        DocLink(title: "Tarwin coverage sequences 18265–18292 (`tarwin/coverage/sequences-18265-18292`) — `coverage/Sequence18265To18292.swift`.", destination: "doc:tarwin/coverage/sequences-18265-18292")

        DocLink(title: "Tarwin coverage sequences 18293–18364 (`tarwin/coverage/sequences-18293-18364`) — `coverage/Sequence18293To18364.swift`.", destination: "doc:tarwin/coverage/sequences-18293-18364")

        DocLink(title: "Tarwin coverage sequences 18365–18471 (`tarwin/coverage/sequences-18365-18471`) — `coverage/Sequence18365To18471.swift`.", destination: "doc:tarwin/coverage/sequences-18365-18471")

        DocLink(title: "Tarwin coverage sequences 18472–18486 (`tarwin/coverage/sequences-18472-18486`) — `coverage/Sequence18472To18486.swift`.", destination: "doc:tarwin/coverage/sequences-18472-18486")

        DocLink(title: "Tarwin coverage sequences 18487–18509 (`tarwin/coverage/sequences-18487-18509`) — `coverage/Sequence18487To18509.swift`.", destination: "doc:tarwin/coverage/sequences-18487-18509")

        DocLink(title: "Tarwin coverage sequences 18510–18539 (`tarwin/coverage/sequences-18510-18539`) — `coverage/Sequence18510To18539.swift`.", destination: "doc:tarwin/coverage/sequences-18510-18539")

        DocLink(title: "Tarwin coverage sequences 18540–18572 (`tarwin/coverage/sequences-18540-18572`) — `coverage/Sequence18540To18572.swift`.", destination: "doc:tarwin/coverage/sequences-18540-18572")

        DocLink(title: "Tarwin coverage sequences 18573–18648 (`tarwin/coverage/sequences-18573-18648`) — `coverage/Sequence18573To18648.swift`.", destination: "doc:tarwin/coverage/sequences-18573-18648")

        DocLink(title: "Tarwin coverage sequences 18649–18715 (`tarwin/coverage/sequences-18649-18715`) — `coverage/Sequence18649To18715.swift`.", destination: "doc:tarwin/coverage/sequences-18649-18715")

        DocLink(title: "Tarwin coverage sequences 18716–18788 (`tarwin/coverage/sequences-18716-18788`) — `coverage/Sequence18716To18788.swift`.", destination: "doc:tarwin/coverage/sequences-18716-18788")

        DocLink(title: "Tarwin coverage sequences 18789–18819 (`tarwin/coverage/sequences-18789-18819`) — `coverage/Sequence18789To18819.swift`.", destination: "doc:tarwin/coverage/sequences-18789-18819")

        DocLink(title: "Tarwin coverage sequences 18820–18862 (`tarwin/coverage/sequences-18820-18862`) — `coverage/Sequence18820To18862.swift`.", destination: "doc:tarwin/coverage/sequences-18820-18862")

        DocLink(title: "Tarwin coverage sequences 18863–18946 (`tarwin/coverage/sequences-18863-18946`) — `coverage/Sequence18863To18946.swift`.", destination: "doc:tarwin/coverage/sequences-18863-18946")

        DocLink(title: "Tarwin coverage sequences 18947–18995 (`tarwin/coverage/sequences-18947-18995`) — `coverage/Sequence18947To18995.swift`.", destination: "doc:tarwin/coverage/sequences-18947-18995")

        DocLink(title: "Tarwin coverage sequences 18996–19021 (`tarwin/coverage/sequences-18996-19021`) — `coverage/Sequence18996To19021.swift`.", destination: "doc:tarwin/coverage/sequences-18996-19021")

        DocLink(title: "Tarwin coverage sequences 19022–19034 (`tarwin/coverage/sequences-19022-19034`) — `coverage/Sequence19022To19034.swift`.", destination: "doc:tarwin/coverage/sequences-19022-19034")

        DocLink(title: "Tarwin coverage sequences 19035–19052 (`tarwin/coverage/sequences-19035-19052`) — `coverage/Sequence19035To19052.swift`.", destination: "doc:tarwin/coverage/sequences-19035-19052")

        DocLink(title: "Tarwin coverage sequences 19053–19104 (`tarwin/coverage/sequences-19053-19104`) — `coverage/Sequence19053To19104.swift`.", destination: "doc:tarwin/coverage/sequences-19053-19104")

        DocLink(title: "Tarwin coverage sequences 19105–19160 (`tarwin/coverage/sequences-19105-19160`) — `coverage/Sequence19105To19160.swift`.", destination: "doc:tarwin/coverage/sequences-19105-19160")

        DocText("Implementation decision ledgers").docHeading(2).tocID("catalogue-decisions")

        DocLink(title: "Tarwin implementation decision ledger (`tarwin/decisions/ledger`) — `decisions/TarwinImplementationDecisionLedger.swift`.", destination: "doc:tarwin/decisions/ledger")

        DocLink(title: "Tessera implementation decision log (`tarwin/decisions/tessera-log`) — `decisions/TesseraImplementationDecisionLog.swift`.", destination: "doc:tarwin/decisions/tessera-log")

        DocLink(title: "Decision ledger conversion integrity (`tarwin/decisions/conversion-integrity`) — `decisions/DecisionsConversionIntegrity.swift`.", destination: "doc:tarwin/decisions/conversion-integrity")

        DocLink(title: "Tessera decision implementation evidence atlas (`tarwin/decisions/tessera-evidence`) — `decisions/TesseraDecisionEvidenceAtlas.swift`.", destination: "doc:tarwin/decisions/tessera-evidence")

        DocText("Additive decision shard gateways").docHeading(3).tocID("catalogue-decision-shard-gateways")

        DocLink(title: "AA decision shard (`tarwin/decisions/shards/aa`) — `decisions/DecisionShardAA.swift`.", destination: "doc:tarwin/decisions/shards/aa")

        DocLink(title: "AC decision shard (`tarwin/decisions/shards/ac`) — `decisions/DecisionShardAC.swift`.", destination: "doc:tarwin/decisions/shards/ac")

        DocLink(title: "AH decision shard (`tarwin/decisions/shards/ah`) — `decisions/DecisionShardAH.swift`.", destination: "doc:tarwin/decisions/shards/ah")

        DocLink(title: "AR decision shard (`tarwin/decisions/shards/ar`) — `decisions/DecisionShardAR.swift`.", destination: "doc:tarwin/decisions/shards/ar")

        DocLink(title: "AX decision shard (`tarwin/decisions/shards/ax`) — `decisions/DecisionShardAX.swift`.", destination: "doc:tarwin/decisions/shards/ax")

        DocLink(title: "BO decision shard (`tarwin/decisions/shards/bo`) — `decisions/DecisionShardBO.swift`.", destination: "doc:tarwin/decisions/shards/bo")

        DocLink(title: "BR decision shard (`tarwin/decisions/shards/br`) — `decisions/DecisionShardBR.swift`.", destination: "doc:tarwin/decisions/shards/br")

        DocLink(title: "DG decision shard (`tarwin/decisions/shards/dg`) — `decisions/DecisionShardDG.swift`.", destination: "doc:tarwin/decisions/shards/dg")

        DocLink(title: "DV decision shard (`tarwin/decisions/shards/dv`) — `decisions/DecisionShardDV.swift`.", destination: "doc:tarwin/decisions/shards/dv")

        DocLink(title: "E2E decision shard (`tarwin/decisions/shards/e2e`) — `decisions/DecisionShardE2E.swift`.", destination: "doc:tarwin/decisions/shards/e2e")

        DocLink(title: "EN decision shard (`tarwin/decisions/shards/en`) — `decisions/DecisionShardEN.swift`.", destination: "doc:tarwin/decisions/shards/en")

        DocLink(title: "EV decision shard (`tarwin/decisions/shards/ev`) — `decisions/DecisionShardEV.swift`.", destination: "doc:tarwin/decisions/shards/ev")

        DocLink(title: "EX decision shard (`tarwin/decisions/shards/ex`) — `decisions/DecisionShardEX.swift`.", destination: "doc:tarwin/decisions/shards/ex")

        DocLink(title: "FZ decision shard (`tarwin/decisions/shards/fz`) — `decisions/DecisionShardFZ.swift`.", destination: "doc:tarwin/decisions/shards/fz")

        DocLink(title: "GP decision shard (`tarwin/decisions/shards/gp`) — `decisions/DecisionShardGP.swift`.", destination: "doc:tarwin/decisions/shards/gp")

        DocLink(title: "HK decision shard (`tarwin/decisions/shards/hk`) — `decisions/DecisionShardHK.swift`.", destination: "doc:tarwin/decisions/shards/hk")

        DocLink(title: "HS decision shard (`tarwin/decisions/shards/hs`) — `decisions/DecisionShardHS.swift`.", destination: "doc:tarwin/decisions/shards/hs")

        DocLink(title: "HV decision shard (`tarwin/decisions/shards/hv`) — `decisions/DecisionShardHV.swift`.", destination: "doc:tarwin/decisions/shards/hv")

        DocLink(title: "IM decision shard (`tarwin/decisions/shards/im`) — `decisions/DecisionShardIM.swift`.", destination: "doc:tarwin/decisions/shards/im")

        DocLink(title: "IP decision shard (`tarwin/decisions/shards/ip`) — `decisions/DecisionShardIP.swift`.", destination: "doc:tarwin/decisions/shards/ip")

        DocLink(title: "JT decision shard (`tarwin/decisions/shards/jt`) — `decisions/DecisionShardJT.swift`.", destination: "doc:tarwin/decisions/shards/jt")

        DocLink(title: "KC decision shard (`tarwin/decisions/shards/kc`) — `decisions/DecisionShardKC.swift`.", destination: "doc:tarwin/decisions/shards/kc")

        DocLink(title: "LD decision shard (`tarwin/decisions/shards/ld`) — `decisions/DecisionShardLD.swift`.", destination: "doc:tarwin/decisions/shards/ld")

        DocLink(title: "LT decision shard (`tarwin/decisions/shards/lt`) — `decisions/DecisionShardLT.swift`.", destination: "doc:tarwin/decisions/shards/lt")

        DocLink(title: "MM decision shard (`tarwin/decisions/shards/mm`) — `decisions/DecisionShardMM.swift`.", destination: "doc:tarwin/decisions/shards/mm")

        DocLink(title: "NET decision shard (`tarwin/decisions/shards/net`) — `decisions/DecisionShardNET.swift`.", destination: "doc:tarwin/decisions/shards/net")

        DocLink(title: "OB decision shard (`tarwin/decisions/shards/ob`) — `decisions/DecisionShardOB.swift`.", destination: "doc:tarwin/decisions/shards/ob")

        DocLink(title: "OH decision shard (`tarwin/decisions/shards/oh`) — `decisions/DecisionShardOH.swift`.", destination: "doc:tarwin/decisions/shards/oh")

        DocLink(title: "PD decision shard (`tarwin/decisions/shards/pd`) — `decisions/DecisionShardPD.swift`.", destination: "doc:tarwin/decisions/shards/pd")

        DocLink(title: "PN decision shard (`tarwin/decisions/shards/pn`) — `decisions/DecisionShardPN.swift`.", destination: "doc:tarwin/decisions/shards/pn")

        DocLink(title: "PO decision shard (`tarwin/decisions/shards/po`) — `decisions/DecisionShardPO.swift`.", destination: "doc:tarwin/decisions/shards/po")

        DocLink(title: "PR decision shard (`tarwin/decisions/shards/pr`) — `decisions/DecisionShardPR.swift`.", destination: "doc:tarwin/decisions/shards/pr")

        DocLink(title: "PT decision shard (`tarwin/decisions/shards/pt`) — `decisions/DecisionShardPT.swift`.", destination: "doc:tarwin/decisions/shards/pt")

        DocLink(title: "PW decision shard (`tarwin/decisions/shards/pw`) — `decisions/DecisionShardPW.swift`.", destination: "doc:tarwin/decisions/shards/pw")

        DocLink(title: "QE decision shard (`tarwin/decisions/shards/qe`) — `decisions/DecisionShardQE.swift`.", destination: "doc:tarwin/decisions/shards/qe")

        DocLink(title: "RC decision shard (`tarwin/decisions/shards/rc`) — `decisions/DecisionShardRC.swift`.", destination: "doc:tarwin/decisions/shards/rc")

        DocLink(title: "RV decision shard (`tarwin/decisions/shards/rv`) — `decisions/DecisionShardRV.swift`.", destination: "doc:tarwin/decisions/shards/rv")

        DocLink(title: "SE decision shard (`tarwin/decisions/shards/se`) — `decisions/DecisionShardSE.swift`.", destination: "doc:tarwin/decisions/shards/se")

        DocLink(title: "ST decision shard (`tarwin/decisions/shards/st`) — `decisions/DecisionShardST.swift`.", destination: "doc:tarwin/decisions/shards/st")

        DocLink(title: "SW decision shard (`tarwin/decisions/shards/sw`) — `decisions/DecisionShardSW.swift`.", destination: "doc:tarwin/decisions/shards/sw")

        DocLink(title: "SY decision shard (`tarwin/decisions/shards/sy`) — `decisions/DecisionShardSY.swift`.", destination: "doc:tarwin/decisions/shards/sy")

        DocLink(title: "TA decision shard (`tarwin/decisions/shards/ta`) — `decisions/DecisionShardTA.swift`.", destination: "doc:tarwin/decisions/shards/ta")

        DocLink(title: "TCP decision shard (`tarwin/decisions/shards/tcp`) — `decisions/DecisionShardTCP.swift`.", destination: "doc:tarwin/decisions/shards/tcp")

        DocLink(title: "TH decision shard (`tarwin/decisions/shards/th`) — `decisions/DecisionShardTH.swift`.", destination: "doc:tarwin/decisions/shards/th")

        DocLink(title: "TJ decision shard (`tarwin/decisions/shards/tj`) — `decisions/DecisionShardTJ.swift`.", destination: "doc:tarwin/decisions/shards/tj")

        DocLink(title: "TL decision shard (`tarwin/decisions/shards/tl`) — `decisions/DecisionShardTL.swift`.", destination: "doc:tarwin/decisions/shards/tl")

        DocLink(title: "TS decision shard (`tarwin/decisions/shards/ts`) — `decisions/DecisionShardTS.swift`.", destination: "doc:tarwin/decisions/shards/ts")

        DocLink(title: "UP decision shard (`tarwin/decisions/shards/up`) — `decisions/DecisionShardUP.swift`.", destination: "doc:tarwin/decisions/shards/up")

        DocLink(title: "VM decision shard (`tarwin/decisions/shards/vm`) — `decisions/DecisionShardVM.swift`.", destination: "doc:tarwin/decisions/shards/vm")

        DocText(#"""
        Additive row shards: `decisions/aa` (76 pages); `decisions/ac` (45 pages); `decisions/ah` (86 pages); `decisions/ar` (78 pages); `decisions/ax` (73 pages); `decisions/bo` (148 pages); `decisions/br` (1 page); `decisions/dg` (1 page); `decisions/dv` (162 pages); `decisions/e2e` (4 pages); `decisions/en` (2 pages); `decisions/ev` (1 page); `decisions/ex` (217 pages); `decisions/fz` (47 pages); `decisions/gp` (84 pages); `decisions/hk` (24 pages); `decisions/hs` (17 pages); `decisions/hv` (37 pages); `decisions/im` (59 pages); `decisions/ip` (101 pages); `decisions/jt` (7 pages); `decisions/kc` (28 pages); `decisions/ld` (156 pages); `decisions/lt` (69 pages); `decisions/mm` (242 pages); `decisions/net` (127 pages); `decisions/ob` (128 pages); `decisions/oh` (1 page); `decisions/pd` (134 pages); `decisions/pn` (73 pages); `decisions/po` (1 page); `decisions/pr` (62 pages); `decisions/pt` (3 pages); `decisions/pw` (151 pages); `decisions/qe` (21 pages); `decisions/rc` (28 pages); `decisions/rv` (5 pages); `decisions/se` (87 pages); `decisions/st` (87 pages); `decisions/sw` (1 page); `decisions/sy` (30 pages); `decisions/ta` (24 pages); `decisions/tcp` (1 page); `decisions/th` (5 pages); `decisions/tj` (9 pages); `decisions/tl` (5 pages); `decisions/ts` (194 pages); `decisions/up` (79 pages); `decisions/vm` (79 pages).
        """#)

        DocText("Specification audit — foundation sections").docHeading(2).tocID("catalogue-spec-audit-foundation")

        DocLink(title: "Tarwin specification audit — foundation (`tarwin/spec-audit/foundation`) — `spec-audit/foundation/FoundationSpecAuditIndex.swift`.", destination: "doc:tarwin/spec-audit/foundation")

        DocLink(title: "Tarwin foundation specification audit verification (`tarwin/spec-audit/foundation/conversion-verification`) — `spec-audit/foundation/FoundationSpecAuditConversionVerification.swift`.", destination: "doc:tarwin/spec-audit/foundation/conversion-verification")

        DocLink(title: "§1 Status, scope and rules for implementers — Partial (`tarwin/spec-audit/foundation/01-status-scope-and-rules`) — `spec-audit/foundation/SpecAudit01StatusScopeAndRules.swift`.", destination: "doc:tarwin/spec-audit/foundation/01-status-scope-and-rules")

        DocLink(title: "§2 Terminology — Informative (`tarwin/spec-audit/foundation/02-terminology`) — `spec-audit/foundation/SpecAudit02Terminology.swift`.", destination: "doc:tarwin/spec-audit/foundation/02-terminology")

        DocLink(title: "§3 Goals, non-goals and related work — Informative (`tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work`) — `spec-audit/foundation/SpecAudit03GoalsNonGoalsAndRelatedWork.swift`.", destination: "doc:tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work")

        DocLink(title: "§4 Architecture — Mechanism (`tarwin/spec-audit/foundation/04-architecture`) — `spec-audit/foundation/SpecAudit04Architecture.swift`.", destination: "doc:tarwin/spec-audit/foundation/04-architecture")

        DocLink(title: "§5 Hardware requirements — Partial (`tarwin/spec-audit/foundation/05-hardware-requirements`) — `spec-audit/foundation/SpecAudit05HardwareRequirements.swift`.", destination: "doc:tarwin/spec-audit/foundation/05-hardware-requirements")

        DocLink(title: "§6 Boot — Partial (`tarwin/spec-audit/foundation/06-boot`) — `spec-audit/foundation/SpecAudit06Boot.swift`.", destination: "doc:tarwin/spec-audit/foundation/06-boot")

        DocLink(title: "§7 Images and the loader — Mechanism (`tarwin/spec-audit/foundation/07-images-and-the-loader`) — `spec-audit/foundation/SpecAudit07ImagesAndTheLoader.swift`.", destination: "doc:tarwin/spec-audit/foundation/07-images-and-the-loader")

        DocLink(title: "§8 The Swift kernel profile — Partial (`tarwin/spec-audit/foundation/08-the-swift-kernel-profile`) — `spec-audit/foundation/SpecAudit08TheSwiftKernelProfile.swift`.", destination: "doc:tarwin/spec-audit/foundation/08-the-swift-kernel-profile")

        DocLink(title: "§9 Objects, handles and rights — Mechanism (`tarwin/spec-audit/foundation/09-objects-handles-and-rights`) — `spec-audit/foundation/SpecAudit09ObjectsHandlesAndRights.swift`.", destination: "doc:tarwin/spec-audit/foundation/09-objects-handles-and-rights")

        DocLink(title: "§10 System calls — Mechanism (`tarwin/spec-audit/foundation/10-system-calls`) — `spec-audit/foundation/SpecAudit10SystemCalls.swift`.", destination: "doc:tarwin/spec-audit/foundation/10-system-calls")

        DocLink(title: "§11 Processes, jobs and threads — Mechanism (`tarwin/spec-audit/foundation/11-processes-jobs-and-threads`) — `spec-audit/foundation/SpecAudit11ProcessesJobsAndThreads.swift`.", destination: "doc:tarwin/spec-audit/foundation/11-processes-jobs-and-threads")

        DocLink(title: "§12 Scheduling — Mechanism (`tarwin/spec-audit/foundation/12-scheduling`) — `spec-audit/foundation/SpecAudit12Scheduling.swift`.", destination: "doc:tarwin/spec-audit/foundation/12-scheduling")

        DocLink(title: "§13 Virtual memory — Mechanism (`tarwin/spec-audit/foundation/13-virtual-memory`) — `spec-audit/foundation/SpecAudit13VirtualMemory.swift`.", destination: "doc:tarwin/spec-audit/foundation/13-virtual-memory")

        DocLink(title: "§14 Kernel memory allocation — Partial (`tarwin/spec-audit/foundation/14-kernel-memory-allocation`) — `spec-audit/foundation/SpecAudit14KernelMemoryAllocation.swift`.", destination: "doc:tarwin/spec-audit/foundation/14-kernel-memory-allocation")

        DocLink(title: "§15 Synchronization — Mechanism (`tarwin/spec-audit/foundation/15-synchronization`) — `spec-audit/foundation/SpecAudit15Synchronization.swift`.", destination: "doc:tarwin/spec-audit/foundation/15-synchronization")

        DocLink(title: "§16 Inter-process communication — Mechanism (`tarwin/spec-audit/foundation/16-inter-process-communication`) — `spec-audit/foundation/SpecAudit16InterProcessCommunication.swift`.", destination: "doc:tarwin/spec-audit/foundation/16-inter-process-communication")

        DocLink(title: "§17 Time and timers — Partial (`tarwin/spec-audit/foundation/17-time-and-timers`) — `spec-audit/foundation/SpecAudit17TimeAndTimers.swift`.", destination: "doc:tarwin/spec-audit/foundation/17-time-and-timers")

        DocLink(title: "§18 Interrupts, exceptions and traps — Partial (`tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps`) — `spec-audit/foundation/SpecAudit18InterruptsExceptionsAndTraps.swift`.", destination: "doc:tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps")

        DocText("Specification audit — systems sections").docHeading(2).tocID("catalogue-spec-audit-systems")

        DocLink(title: "Tarwin specification audit — systems (`tarwin/spec-audit/systems`) — `spec-audit/systems/SystemsSpecAuditIndex.swift`.", destination: "doc:tarwin/spec-audit/systems")

        DocLink(title: "Tarwin systems specification audit verification (`tarwin/spec-audit/systems/conversion-verification`) — `spec-audit/systems/SystemsSpecAuditConversionVerification.swift`.", destination: "doc:tarwin/spec-audit/systems/conversion-verification")

        DocLink(title: "§19 Device access and the kernel side of DeviceKit — Partial (`tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit`) — `spec-audit/systems/Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit")

        DocLink(title: "§20 Storage — Partial (`tarwin/spec-audit/systems/20-storage`) — `spec-audit/systems/Section20StorageAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/20-storage")

        DocLink(title: "§21 Networking — Partial (`tarwin/spec-audit/systems/21-networking`) — `spec-audit/systems/Section21NetworkingAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/21-networking")

        DocLink(title: "§22 GPU and accelerator support — Partial (`tarwin/spec-audit/systems/22-gpu-and-accelerator-support`) — `spec-audit/systems/Section22GPUAndAcceleratorSupportAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/22-gpu-and-accelerator-support")

        DocLink(title: "§23 The hypervisor — Partial (`tarwin/spec-audit/systems/23-the-hypervisor`) — `spec-audit/systems/Section23HypervisorAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/23-the-hypervisor")

        DocLink(title: "§24 The reference virtual machine monitor — Partial (`tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor`) — `spec-audit/systems/Section24ReferenceVirtualMachineMonitorAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor")

        DocLink(title: "§25 Security — Partial (`tarwin/spec-audit/systems/25-security`) — `spec-audit/systems/Section25SecurityAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/25-security")

        DocLink(title: "§26 Power and thermal management — Mechanism (`tarwin/spec-audit/systems/26-power-and-thermal-management`) — `spec-audit/systems/Section26PowerAndThermalManagementAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/26-power-and-thermal-management")

        DocLink(title: "§27 Probes — Partial (`tarwin/spec-audit/systems/27-probes`) — `spec-audit/systems/Section27ProbesAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/27-probes")

        DocLink(title: "§28 Observability and debugging — Partial (`tarwin/spec-audit/systems/28-observability-and-debugging`) — `spec-audit/systems/Section28ObservabilityAndDebuggingAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/28-observability-and-debugging")

        DocLink(title: "§29 Updates and soft reboot — Mechanism (`tarwin/spec-audit/systems/29-updates-and-soft-reboot`) — `spec-audit/systems/Section29UpdatesAndSoftRebootAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/29-updates-and-soft-reboot")

        DocLink(title: "§30 Panics, watchdogs and recovery — Partial (`tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery`) — `spec-audit/systems/Section30PanicsWatchdogsAndRecoveryAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery")

        DocLink(title: "§31 LibTessera on Tarwin — Partial (`tarwin/spec-audit/systems/31-libtessera-on-tarwin`) — `spec-audit/systems/Section31LibTesseraOnTarwinAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/31-libtessera-on-tarwin")

        DocLink(title: "§32 Limits — Partial (`tarwin/spec-audit/systems/32-limits`) — `spec-audit/systems/Section32LimitsAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/32-limits")

        DocLink(title: "§33 Versioning — Mechanism (`tarwin/spec-audit/systems/33-versioning`) — `spec-audit/systems/Section33VersioningAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/33-versioning")

        DocLink(title: "§34 Conformance and performance — Gap (`tarwin/spec-audit/systems/34-conformance-and-performance`) — `spec-audit/systems/Section34ConformanceAndPerformanceAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/34-conformance-and-performance")

        DocLink(title: "§35 Diagnostics — Partial (`tarwin/spec-audit/systems/35-diagnostics`) — `spec-audit/systems/Section35DiagnosticsAudit.swift`.", destination: "doc:tarwin/spec-audit/systems/35-diagnostics")

        DocText("Validation and operator guides").docHeading(2).tocID("catalogue-validation")

        DocLink(title: "Tarwin validation, boot and hosted operation (`tarwin/validation`) — `validation/ValidationGuide.swift`.", destination: "doc:tarwin/validation")

        DocLink(title: "Tarwin operator-guide conversion integrity (`tarwin/validation/conversion-integrity`) — `validation/ConversionIntegrity.swift`.", destination: "doc:tarwin/validation/conversion-integrity")

        DocLink(title: "Tarwin 26.11.1 acceptance (`tarwin/validation/acceptance`) — `validation/AcceptanceConformance.swift`.", destination: "doc:tarwin/validation/acceptance")

        DocLink(title: "Conformance guest (`tarwin/validation/conformance-guest`) — `validation/ConformanceGuest.swift`.", destination: "doc:tarwin/validation/conformance-guest")

        DocLink(title: "HOSTED composition checks (`tarwin/validation/hosted-composition-checks`) — `validation/HostedCompositionChecks.swift`.", destination: "doc:tarwin/validation/hosted-composition-checks")

        DocLink(title: "Hosted conformance execution (`tarwin/validation/hosted-conformance-execution`) — `validation/HostedConformanceExecution.swift`.", destination: "doc:tarwin/validation/hosted-conformance-execution")

        DocLink(title: "Hosted I/O acceptance: preflight and witnesses (`tarwin/validation/hosted-io-acceptance`) — `validation/HostedIOAcceptance.swift`.", destination: "doc:tarwin/validation/hosted-io-acceptance")

        DocLink(title: "Tarwin malformed-input harnesses (`tarwin/validation/malformed-input-harnesses`) — `validation/MalformedInputHarnesses.swift`.", destination: "doc:tarwin/validation/malformed-input-harnesses")

        DocLink(title: "Tarwin massive-scale conformance (`tarwin/validation/massive-scale-conformance`) — `validation/MassiveScaleConformance.swift`.", destination: "doc:tarwin/validation/massive-scale-conformance")

        DocText("Package-owned validation probes and hosted harnesses").docHeading(3).tocID("catalogue-package-owned-validation")

        DocLink(title: "GuestController (`tarwin/validation/virtio-guest-controller`) — `package-owned/VirtioGuestControllerValidation.swift`.", destination: "doc:tarwin/validation/virtio-guest-controller")

        DocLink(title: "aarch64 transfer probe (`tarwin/validation/aarch64-transfer-probe`) — `package-owned/AArch64TransferProbeValidation.swift`.", destination: "doc:tarwin/validation/aarch64-transfer-probe")

        DocLink(title: "UEFI firmware interop (`tarwin/validation/uefi-firmware-interop`) — `package-owned/FirmwareProbeValidation.swift`.", destination: "doc:tarwin/validation/uefi-firmware-interop")

        DocLink(title: "rv64 transfer probe (`tarwin/validation/rv64-transfer-probe`) — `package-owned/RV64TransferProbeValidation.swift`.", destination: "doc:tarwin/validation/rv64-transfer-probe")

        DocLink(title: "VHE host exception probe (`tarwin/validation/vhe-host-exception-probe`) — `package-owned/VHEProbeValidation.swift`.", destination: "doc:tarwin/validation/vhe-host-exception-probe")

        DocLink(title: "x64 transfer probe (`tarwin/validation/x64-transfer-probe`) — `package-owned/X64TransferProbeValidation.swift`.", destination: "doc:tarwin/validation/x64-transfer-probe")

        DocLink(title: "Hosted block device (H4) (`tarwin/validation/hosted-block-device`) — `package-owned/HostedBlockDeviceValidation.swift`.", destination: "doc:tarwin/validation/hosted-block-device")

        DocLink(title: "AArch64 stage-2 execution diagnostic (`tarwin/validation/aarch64-stage-two-execution`) — `package-owned/ArmStageTwoProbeValidation.swift`.", destination: "doc:tarwin/validation/aarch64-stage-two-execution")

        DocLink(title: "Guest-entry and second-level translation diagnostics (§23.2–3) (`tarwin/validation/stage-two-translation-diagnostics`) — `package-owned/StageTwoHarnessValidation.swift`.", destination: "doc:tarwin/validation/stage-two-translation-diagnostics")

        DocLink(title: "The VMX machine monitor (§23.3, decision HV-026) (`tarwin/validation/vmx-machine-monitor`) — `package-owned/VMXMachineValidation.swift`.", destination: "doc:tarwin/validation/vmx-machine-monitor")

        DocLink(title: "Hosted image loading (`tarwin/validation/hosted-image-loading`) — `package-owned/HostedImageLoadingValidation.swift`.", destination: "doc:tarwin/validation/hosted-image-loading")

        DocLink(title: "Loader execution probe (`tarwin/validation/loader-execution-probe`) — `package-owned/LoaderExecutionProbeValidation.swift`.", destination: "doc:tarwin/validation/loader-execution-probe")

        DocLink(title: "Disposable QEMU signing fixture (`tarwin/validation/qemu-signing-fixture`) — `package-owned/SignFixtureValidation.swift`.", destination: "doc:tarwin/validation/qemu-signing-fixture")

        DocLink(title: "Hosted Tarwin memory (`tarwin/validation/hosted-memory`) — `package-owned/HostedTarwinMemoryValidation.swift`.", destination: "doc:tarwin/validation/hosted-memory")

        DocLink(title: "Hosted network endpoints and filtering (H4) (`tarwin/validation/hosted-network-endpoints`) — `package-owned/HostedNetworkValidation.swift`.", destination: "doc:tarwin/validation/hosted-network-endpoints")

        DocLink(title: "tarwin-net adversarial audit vs Tarwin.md §21 and LibTessera.md §15 (`tarwin/validation/net-adversarial-audit`) — `package-owned/TarwinNetAuditValidation.swift`.", destination: "doc:tarwin/validation/net-adversarial-audit")

        DocLink(title: "Native hit probe (`tarwin/validation/native-hit-probe`) — `package-owned/NativeHitProbeValidation.swift`.", destination: "doc:tarwin/validation/native-hit-probe")

        DocLink(title: "Security execution probe (`tarwin/validation/security-execution-probe`) — `package-owned/SecurityExecutionProbeValidation.swift`.", destination: "doc:tarwin/validation/security-execution-probe")

        DocLink(title: "Speculation execution probe (`tarwin/validation/speculation-execution-probe`) — `package-owned/SpeculationExecutionProbeValidation.swift`.", destination: "doc:tarwin/validation/speculation-execution-probe")

        DocLink(title: "Hosted gate protocol, version 1 (`tarwin/validation/hosted-gate-protocol`) — `package-owned/HostedGateProtocolValidation.swift`.", destination: "doc:tarwin/validation/hosted-gate-protocol")

        DocLink(title: "Execution code in a firmware guest (`tarwin/validation/execution-code-firmware-guest`) — `package-owned/ExecutionProbeValidation.swift`.", destination: "doc:tarwin/validation/execution-code-firmware-guest")

        DocLink(title: "System calls from a user process, on a target (`tarwin/validation/user-trap-probe`) — `package-owned/UserTrapProbeValidation.swift`.", destination: "doc:tarwin/validation/user-trap-probe")

        DocLink(title: "Hosted TRFS mount and shared folders (H4) (`tarwin/validation/hosted-trfs-mount-shared-folders`) — `package-owned/HostedTRFSValidation.swift`.", destination: "doc:tarwin/validation/hosted-trfs-mount-shared-folders")

        DocLink(title: "Debug guest storage check (`tarwin/validation/debug-guest-storage-check`) — `package-owned/GuestIOValidation.swift`.", destination: "doc:tarwin/validation/debug-guest-storage-check")

        DocLink(title: "Platform implementation status — 26.11.1 (`tarwin/validation/platform-implementation-status`) — `package-owned/PlatformImplementationStatus.swift`.", destination: "doc:tarwin/validation/platform-implementation-status")

        DocLink(title: "Tarwin conformance harness (`tarwin/conformance/harness`) — `conformance/ConformanceHarness.swift`.", destination: "doc:tarwin/conformance/harness")

        DocLink(title: "Tarwin limit conformance (`tarwin/conformance/limits`) — `conformance/LimitEvidence.swift`.", destination: "doc:tarwin/conformance/limits")

        DocLink(title: "Tarwin performance evidence (`tarwin/conformance/performance`) — `conformance/PerformanceEvidence.swift`.", destination: "doc:tarwin/conformance/performance")

        DocLink(title: "Tarwin QEMU execution evidence (`tarwin/conformance/qemu-execution`) — `conformance/QemuExecutionEvidence.swift`.", destination: "doc:tarwin/conformance/qemu-execution")

        DocLink(title: "Tarwin reference-ISA evidence (`tarwin/conformance/reference-isa`) — `conformance/ReferenceISAEvidence.swift`.", destination: "doc:tarwin/conformance/reference-isa")

        DocText("Boot and release-packaging operator contracts").docHeading(2).tocID("catalogue-package-owned")

        DocLink(title: "Processor startup and machine security (`tarwin/boot/processor-startup`) — `tarwin-boot/ProcessorStartup.swift`.", destination: "doc:tarwin/boot/processor-startup")

        DocLink(title: "Kernel boot handoff (`tarwin/boot/handoff`) — `tarwin-boot/BootHandoff.swift`.", destination: "doc:tarwin/boot/handoff")

        DocLink(title: "Measured boot and firmware services (`tarwin/boot/measured-boot`) — `tarwin-boot/MeasuredBoot.swift`.", destination: "doc:tarwin/boot/measured-boot")

        DocLink(title: "Early debug console authority (`tarwin/boot/early-debug-console`) — `tarwin-boot/EarlyDebugConsole.swift`.", destination: "doc:tarwin/boot/early-debug-console")

        DocLink(title: "Boot entropy and the secure element (`tarwin/boot/entropy-and-secure-element`) — `tarwin-boot/BootEntropyAndSecureElement.swift`.", destination: "doc:tarwin/boot/entropy-and-secure-element")

        DocLink(title: "Kernel boot-set inventory (`tarwin/boot/boot-set-inventory`) — `tarwin-boot/BootSetInventory.swift`.", destination: "doc:tarwin/boot/boot-set-inventory")

        DocLink(title: "Device-tree overlay application (`tarwin/boot/device-tree-overlays`) — `tarwin-boot/DeviceTreeOverlays.swift`.", destination: "doc:tarwin/boot/device-tree-overlays")

        DocLink(title: "Firmware services admission (`tarwin/boot/firmware-services`) — `tarwin-boot/FirmwareServices.swift`.", destination: "doc:tarwin/boot/firmware-services")

        DocLink(title: "Kernel entry admission (`tarwin/boot/kernel-entry`) — `tarwin-boot/KernelEntryAdmission.swift`.", destination: "doc:tarwin/boot/kernel-entry")

        DocLink(title: "Memory inventory and heap establishment (`tarwin/boot/memory-and-heap`) — `tarwin-boot/MemoryAndHeap.swift`.", destination: "doc:tarwin/boot/memory-and-heap")

        DocLink(title: "Runtime measurement continuation (`tarwin/boot/runtime-measurement`) — `tarwin-boot/RuntimeMeasurement.swift`.", destination: "doc:tarwin/boot/runtime-measurement")

        DocLink(title: "Boot slot selection and rollback floor (`tarwin/boot/slot-selection`) — `tarwin-boot/SlotSelection.swift`.", destination: "doc:tarwin/boot/slot-selection")

        DocLink(title: "End-to-end QEMU boot validation (`tarwin/boot/end-to-end-validation`) — `package-owned/EndToEndBootValidation.swift`.", destination: "doc:tarwin/boot/end-to-end-validation")

        DocLink(title: "tarboot raw payload for SoC boot chains (`tarwin/boot/soc-chain-operator-contract`) — `package-owned/SoCChainOperatorContract.swift`.", destination: "doc:tarwin/boot/soc-chain-operator-contract")

        DocLink(title: "tarboot as a PE32+ UEFI application (`tarwin/boot/uefi-chain-operator-contract`) — `package-owned/UEFIChainOperatorContract.swift`.", destination: "doc:tarwin/boot/uefi-chain-operator-contract")

        DocLink(title: "packaging (`tarwin/release-packaging`) — `package-owned/ReleasePackaging.swift`.", destination: "doc:tarwin/release-packaging")

        DocText("libtessera pages").docHeading(2).tocID("catalogue-libtessera")

        DocLink(title: "LibTessera native architecture (`tarwin/libtessera/architecture`) — `libtessera/Architecture.swift`.", destination: "doc:tarwin/libtessera/architecture")

        DocLink(title: "LibTessera channel wire format (`tarwin/libtessera/wire-format`) — `libtessera/WireFormat.swift`.", destination: "doc:tarwin/libtessera/wire-format")

        DocLink(title: "LibTessera submission rings (`tarwin/libtessera/submission-rings`) — `libtessera/SubmissionRings.swift`.", destination: "doc:tarwin/libtessera/submission-rings")

        DocLink(title: "LibTessera System services (`tarwin/libtessera/system-services`) — `libtessera/SystemServices.swift`.", destination: "doc:tarwin/libtessera/system-services")

        DocLink(title: "LibTessera startup and runtime (`tarwin/libtessera/startup-runtime`) — `libtessera/StartupAndRuntime.swift`.", destination: "doc:tarwin/libtessera/startup-runtime")

        DocLink(title: "LibTessera user trace rings (`tarwin/libtessera/trace-rings`) — `libtessera/TraceRings.swift`.", destination: "doc:tarwin/libtessera/trace-rings")

        DocLink(title: "LibTessera grants and presence (`tarwin/libtessera/grants-presence`) — `libtessera/GrantsAndPresence.swift`.", destination: "doc:tarwin/libtessera/grants-presence")

        DocLink(title: "LibTessera network endpoints (`tarwin/libtessera/network-endpoints`) — `libtessera/NetworkEndpoints.swift`.", destination: "doc:tarwin/libtessera/network-endpoints")

        DocLink(title: "LibTessera stream formats (`tarwin/libtessera/stream-formats`) — `libtessera/StreamFormats.swift`.", destination: "doc:tarwin/libtessera/stream-formats")

        DocLink(title: "LibTessera performance sessions (`tarwin/libtessera/performance-sessions`) — `libtessera/PerformanceSessions.swift`.", destination: "doc:tarwin/libtessera/performance-sessions")

        DocLink(title: "Debug exceptions (`tarwin/libtessera/debug-exceptions`) — `libtessera/DebugAndExceptions.swift`.", destination: "doc:tarwin/libtessera/debug-exceptions")

        DocLink(title: "Attestation evidence (`tarwin/libtessera/attestation-evidence`) — `libtessera/AttestationEvidence.swift`.", destination: "doc:tarwin/libtessera/attestation-evidence")

        DocLink(title: "Channels, files and namespaces (`tarwin/libtessera/channels-files-namespaces`) — `libtessera/ChannelsFilesAndNamespaces.swift`.", destination: "doc:tarwin/libtessera/channels-files-namespaces")

        DocLink(title: "Devices, power and performance (`tarwin/libtessera/devices-power-performance`) — `libtessera/DevicesPowerAndPerformance.swift`.", destination: "doc:tarwin/libtessera/devices-power-performance")

        DocLink(title: "Kernel log text (`tarwin/libtessera/kernel-log-text`) — `libtessera/KernelLogText.swift`.", destination: "doc:tarwin/libtessera/kernel-log-text")

        DocLink(title: "Memory, threads and time (`tarwin/libtessera/memory-threads-time`) — `libtessera/MemoryThreadsAndTime.swift`.", destination: "doc:tarwin/libtessera/memory-threads-time")

        DocLink(title: "LibTessera power and wake locks (`tarwin/libtessera/power-wake-locks`) — `libtessera/PowerAndWakeLocks.swift`.", destination: "doc:tarwin/libtessera/power-wake-locks")

        DocLink(title: "LibTessera service transports (`tarwin/libtessera/service-transports`) — `libtessera/ServiceTransports.swift`.", destination: "doc:tarwin/libtessera/service-transports")

        DocLink(title: "LibTessera task object information (`tarwin/libtessera/task-object-info`) — `libtessera/TaskObjectInfo.swift`.", destination: "doc:tarwin/libtessera/task-object-info")

        DocText("Release packaging subsystem").docHeading(2).tocID("catalogue-packaging")

        DocLink(title: "Tarwin release packaging (`tarwin/packaging`) — `packaging/PackagingGuide.swift`.", destination: "doc:tarwin/packaging")

        DocLink(title: "Tarwin mirror distribution (`tarwin/packaging/mirror-distribution`) — `packaging/MirrorDistribution.swift`.", destination: "doc:tarwin/packaging/mirror-distribution")

        DocLink(title: "Tarwin packaging operations (`tarwin/packaging/operations`) — `packaging/PackagingOperations.swift`.", destination: "doc:tarwin/packaging/operations")

        DocLink(title: "Tarwin release artifacts (`tarwin/packaging/release-artifacts`) — `packaging/ReleaseArtifacts.swift`.", destination: "doc:tarwin/packaging/release-artifacts")

        DocText("tarboot boot chain").docHeading(2).tocID("catalogue-tarboot")

        DocLink(title: "tarboot boot-chain architecture (`tarwin/tarboot/architecture`) — `tarboot/Architecture.swift`.", destination: "doc:tarwin/tarboot/architecture")

        DocLink(title: "tarboot measured boot and handoff (`tarwin/tarboot/measured-boot-handoff`) — `tarboot/MeasuredBootHandoff.swift`.", destination: "doc:tarwin/tarboot/measured-boot-handoff")

        DocLink(title: "tarboot platform admission (`tarwin/tarboot/platform-admission`) — `tarboot/PlatformAdmission.swift`.", destination: "doc:tarwin/tarboot/platform-admission")

        DocLink(title: "tarboot native-image admission evidence (`tarwin/tarboot/image-admission-evidence`) — `tarboot/BootImageAdmissionEvidence.swift`.", destination: "doc:tarwin/tarboot/image-admission-evidence")

        DocLink(title: "tarboot kernel command options (`tarwin/tarboot/kernel-command-options`) — `tarboot/BootCommandOptions.swift`.", destination: "doc:tarwin/tarboot/kernel-command-options")

        DocLink(title: "tarboot kernel placement (`tarwin/tarboot/kernel-placement`) — `tarboot/KernelPlacement.swift`.", destination: "doc:tarwin/tarboot/kernel-placement")

        DocLink(title: "tarboot diagnostics and the panic-record handoff (`tarwin/tarboot/diagnostics-and-panic-record`) — `tarboot/BootDiagnosticsAndPanicRecord.swift`.", destination: "doc:tarwin/tarboot/diagnostics-and-panic-record")

        DocLink(title: "tarboot boot-set archive and protected slots (`tarwin/tarboot/boot-set-archive-and-slots`) — `tarboot/BootSetArchiveAndSlots.swift`.", destination: "doc:tarwin/tarboot/boot-set-archive-and-slots")

        DocLink(title: "tarboot firmware IOMMU evidence (`tarwin/tarboot/firmware-iommu-evidence`) — `tarboot/FirmwareIOMMUEvidence.swift`.", destination: "doc:tarwin/tarboot/firmware-iommu-evidence")

        DocText("Driver contracts").docHeading(2).tocID("catalogue-drivers")

        DocLink(title: "Driver evidence and ownership (`tarwin/drivers/evidence-ownership`) — `drivers/DriverEvidenceModel.swift`.", destination: "doc:tarwin/drivers/evidence-ownership")

        DocLink(title: "Zoned storage drivers (`tarwin/drivers/zoned-storage`) — `drivers/ZonedStorage.swift`.", destination: "doc:tarwin/drivers/zoned-storage")

        DocLink(title: "SCMI platform sensors (`tarwin/drivers/scmi-sensors`) — `drivers/SCMISensors.swift`.", destination: "doc:tarwin/drivers/scmi-sensors")

        DocLink(title: "ACPI thermal evidence (`tarwin/drivers/acpi-thermal-evidence`) — `drivers/ACPIThermalEvidence.swift`.", destination: "doc:tarwin/drivers/acpi-thermal-evidence")

        DocLink(title: "ACPI thermal relationships (`tarwin/drivers/acpi-thermal-relationships`) — `drivers/ACPIThermalRelationships.swift`.", destination: "doc:tarwin/drivers/acpi-thermal-relationships")

        DocLink(title: "SPI and the PL022 controller (`tarwin/drivers/spi-pl022`) — `drivers/PL022SPI.swift`.", destination: "doc:tarwin/drivers/spi-pl022")

        DocLink(title: "DesignWare I2C high-speed mode (`tarwin/drivers/designware-i2c-high-speed`) — `drivers/DesignWareI2CHighSpeed.swift`.", destination: "doc:tarwin/drivers/designware-i2c-high-speed")

        DocLink(title: "GPIO-controlled SPI chip selects (`tarwin/drivers/spi-gpio-chip-selects`) — `drivers/GPIOSPIChipSelects.swift`.", destination: "doc:tarwin/drivers/spi-gpio-chip-selects")

        DocLink(title: "GPIO pin muxing (`tarwin/drivers/pin-control-gpio`) — `drivers/PinControlGPIO.swift`.", destination: "doc:tarwin/drivers/pin-control-gpio")

        DocLink(title: "Wi-Fi station driver (`tarwin/drivers/wifi-station`) — `drivers/WiFiStationDriver.swift`.", destination: "doc:tarwin/drivers/wifi-station")

        DocLink(title: "Network frame flow classification (`tarwin/drivers/network-frame-classification`) — `drivers/NetworkFrameClassification.swift`.", destination: "doc:tarwin/drivers/network-frame-classification")

        DocLink(title: "Network interface family (`tarwin/drivers/network-interface-family`) — `drivers/NetworkInterfaceFamily.swift`.", destination: "doc:tarwin/drivers/network-interface-family")

        DocLink(title: "UFS power management (`tarwin/drivers/ufs-power`) — `drivers/UFSPowerManagement.swift`.", destination: "doc:tarwin/drivers/ufs-power")

        DocLink(title: "USB4 DROM identity (`tarwin/drivers/usb4-drom-identity`) — `drivers/Usb4DromIdentity.swift`.", destination: "doc:tarwin/drivers/usb4-drom-identity")

        DocLink(title: "virtio-net receive filtering (`tarwin/drivers/virtio-net-receive-filtering`) — `drivers/VirtioNetReceiveFilter.swift`.", destination: "doc:tarwin/drivers/virtio-net-receive-filtering")

        DocText("aarch64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-aarch64")

        DocLink(title: "Tarwin aarch64 architecture (`tarwin/arch-aarch64`) — `tarwin-arch-aarch64/ArchitectureOverview.swift`.", destination: "doc:tarwin/arch-aarch64")

        DocLink(title: "aarch64 execution protection (`tarwin/arch-aarch64/execution-protection`) — `tarwin-arch-aarch64/ExecutionProtection.swift`.", destination: "doc:tarwin/arch-aarch64/execution-protection")

        DocLink(title: "aarch64 firmware, power and hypervisor boundary (`tarwin/arch-aarch64/firmware-power-hypervisor`) — `tarwin-arch-aarch64/FirmwarePowerHypervisor.swift`.", destination: "doc:tarwin/arch-aarch64/firmware-power-hypervisor")

        DocLink(title: "aarch64 interrupts and time (`tarwin/arch-aarch64/interrupts-time`) — `tarwin-arch-aarch64/InterruptsAndTime.swift`.", destination: "doc:tarwin/arch-aarch64/interrupts-time")

        DocLink(title: "aarch64 memory and translation (`tarwin/arch-aarch64/memory-translation`) — `tarwin-arch-aarch64/MemoryAndTranslation.swift`.", destination: "doc:tarwin/arch-aarch64/memory-translation")

        DocLink(title: "aarch64 stage-two translation control (`tarwin/arch-aarch64/stage-two-translation-control`) — `tarwin-arch-aarch64/HypervisorStageTwoTranslation.swift`.", destination: "doc:tarwin/arch-aarch64/stage-two-translation-control")

        DocLink(title: "aarch64 nested virtualization (`tarwin/arch-aarch64/nested-virtualization`) — `tarwin-arch-aarch64/NestedVirtualization.swift`.", destination: "doc:tarwin/arch-aarch64/nested-virtualization")

        DocLink(title: "aarch64 Arm CCA realms (`tarwin/arch-aarch64/arm-cca-realms`) — `tarwin-arch-aarch64/ConfidentialComputing.swift`.", destination: "doc:tarwin/arch-aarch64/arm-cca-realms")

        DocLink(title: "aarch64 virtual interrupt CPU interface (`tarwin/arch-aarch64/virtual-interrupt-cpu-interface`) — `tarwin-arch-aarch64/VirtualInterruptCPUInterface.swift`.", destination: "doc:tarwin/arch-aarch64/virtual-interrupt-cpu-interface")

        DocText("Tarwin arch hosted pages").docHeading(2).tocID("catalogue-tarwin-arch-hosted")

        DocLink(title: "Hosted translation-cache validation (`tarwin/arch-hosted/memory-validation`) — `tarwin-arch-hosted/HostedMemoryValidation.swift`.", destination: "doc:tarwin/arch-hosted/memory-validation")

        DocLink(title: "Hosted protected-memory validation (`tarwin/arch-hosted/protected-memory`) — `tarwin-arch-hosted/HostedProtectedMemoryValidation.swift`.", destination: "doc:tarwin/arch-hosted/protected-memory")

        DocLink(title: "Hosted TPM protected-state validation (`tarwin/arch-hosted/tpm-protected-state`) — `tarwin-arch-hosted/HostedTPMProtectedStateValidation.swift`.", destination: "doc:tarwin/arch-hosted/tpm-protected-state")

        DocLink(title: "Hosted device-interrupt validation (`tarwin/arch-hosted/device-interrupts`) — `tarwin-arch-hosted/HostedDeviceInterruptValidation.swift`.", destination: "doc:tarwin/arch-hosted/device-interrupts")

        DocLink(title: "Hosted doorbell validation (`tarwin/arch-hosted/device-doorbells`) — `tarwin-arch-hosted/HostedDoorbellValidation.swift`.", destination: "doc:tarwin/arch-hosted/device-doorbells")

        DocLink(title: "Hosted firmware validation (`tarwin/arch-hosted/device-firmware`) — `tarwin-arch-hosted/HostedFirmwareValidation.swift`.", destination: "doc:tarwin/arch-hosted/device-firmware")

        DocLink(title: "Hosted serial-console validation (`tarwin/arch-hosted/serial-console`) — `tarwin-arch-hosted/HostedBootConsoleValidation.swift`.", destination: "doc:tarwin/arch-hosted/serial-console")

        DocLink(title: "Hosted framebuffer-console validation (`tarwin/arch-hosted/framebuffer-console`) — `tarwin-arch-hosted/HostedFramebufferConsoleValidation.swift`.", destination: "doc:tarwin/arch-hosted/framebuffer-console")

        DocLink(title: "Hosted runtime-services validation (`tarwin/arch-hosted/runtime-services`) — `tarwin-arch-hosted/HostedRuntimeServicesValidation.swift`.", destination: "doc:tarwin/arch-hosted/runtime-services")

        DocLink(title: "Hosted panic validation (`tarwin/arch-hosted/panic`) — `tarwin-arch-hosted/HostedPanicValidation.swift`.", destination: "doc:tarwin/arch-hosted/panic")

        DocLink(title: "Hosted debug-image validation (`tarwin/arch-hosted/debug-image`) — `tarwin-arch-hosted/HostedDebugImageValidation.swift`.", destination: "doc:tarwin/arch-hosted/debug-image")

        DocLink(title: "Hosted frequency validation (`tarwin/arch-hosted/frequency`) — `tarwin-arch-hosted/HostedFrequencyValidation.swift`.", destination: "doc:tarwin/arch-hosted/frequency")

        DocLink(title: "Hosted idle validation (`tarwin/arch-hosted/idle-validation`) — `tarwin-arch-hosted/HostedIdleValidation.swift`.", destination: "doc:tarwin/arch-hosted/idle-validation")

        DocLink(title: "Hosted NVMe validation (`tarwin/arch-hosted/nvme-validation`) — `tarwin-arch-hosted/HostedNVMeValidation.swift`.", destination: "doc:tarwin/arch-hosted/nvme-validation")

        DocLink(title: "Hosted nested virtualization validation (`tarwin/arch-hosted/nested-virtualization-validation`) — `tarwin-arch-hosted/HostedNestedVirtualizationValidation.swift`.", destination: "doc:tarwin/arch-hosted/nested-virtualization-validation")

        DocLink(title: "Hosted PCI validation (`tarwin/arch-hosted/pci`) — `tarwin-arch-hosted/HostedPCIValidation.swift`.", destination: "doc:tarwin/arch-hosted/pci")

        DocLink(title: "Hosted paravirtual guest validation (`tarwin/arch-hosted/paravirtual-guest-validation`) — `tarwin-arch-hosted/HostedParavirtualGuestValidation.swift`.", destination: "doc:tarwin/arch-hosted/paravirtual-guest-validation")

        DocLink(title: "Hosted processor validation (`tarwin/arch-hosted/processors`) — `tarwin-arch-hosted/HostedProcessorValidation.swift`.", destination: "doc:tarwin/arch-hosted/processors")

        DocLink(title: "Hosted security-admission validation (`tarwin/arch-hosted/security-admission`) — `tarwin-arch-hosted/HostedSecurityAdmissionValidation.swift`.", destination: "doc:tarwin/arch-hosted/security-admission")

        DocLink(title: "Hosted system-call entry validation (`tarwin/arch-hosted/system-call-entry-validation`) — `tarwin-arch-hosted/HostedSystemCallEntryValidation.swift`.", destination: "doc:tarwin/arch-hosted/system-call-entry-validation")

        DocLink(title: "Hosted time validation (`tarwin/arch-hosted/time-validation`) — `tarwin-arch-hosted/HostedTimeValidation.swift`.", destination: "doc:tarwin/arch-hosted/time-validation")

        DocLink(title: "Hosted user-copy validation (`tarwin/arch-hosted/user-copy-validation`) — `tarwin-arch-hosted/HostedUserCopyValidation.swift`.", destination: "doc:tarwin/arch-hosted/user-copy-validation")

        DocLink(title: "Hosted virtualization validation (`tarwin/arch-hosted/virtualization-validation`) — `tarwin-arch-hosted/HostedVirtualizationValidation.swift`.", destination: "doc:tarwin/arch-hosted/virtualization-validation")

        DocLink(title: "Hosted shared virtual addressing validation (`tarwin/arch-hosted/shared-virtual-addressing`) — `tarwin-arch-hosted/HostedSharedAddressingValidation.swift`.", destination: "doc:tarwin/arch-hosted/shared-virtual-addressing")

        DocText("rv64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-rv64")

        DocLink(title: "Tarwin rv64 architecture port (`tarwin/arch/rv64`) — `tarwin-arch-rv64/ArchitecturePort.swift`.", destination: "doc:tarwin/arch/rv64")

        DocLink(title: "rv64 control flow and hypervisor boundary (`tarwin/arch/rv64/control-flow-hypervisor`) — `tarwin-arch-rv64/ControlFlowHypervisor.swift`.", destination: "doc:tarwin/arch/rv64/control-flow-hypervisor")

        DocLink(title: "rv64 interrupts, time and power (`tarwin/arch/rv64/interrupts-time-power`) — `tarwin-arch-rv64/InterruptsTimePower.swift`.", destination: "doc:tarwin/arch/rv64/interrupts-time-power")

        DocLink(title: "rv64 translation and memory ownership (`tarwin/arch/rv64/translation`) — `tarwin-arch-rv64/TranslationMemory.swift`.", destination: "doc:tarwin/arch/rv64/translation")

        DocLink(title: "Tarwin rv64 IOMMU (`tarwin/arch/rv64/iommu`) — `tarwin-arch-rv64/IOMMU.swift`.", destination: "doc:tarwin/arch/rv64/iommu")

        DocLink(title: "rv64 confidential computing boundary (`tarwin/arch/rv64/confidential-computing`) — `tarwin-arch-rv64/ConfidentialComputing.swift`.", destination: "doc:tarwin/arch/rv64/confidential-computing")

        DocLink(title: "rv64 debug triggers (`tarwin/arch/rv64/debug-triggers`) — `tarwin-arch-rv64/DebugTriggers.swift`.", destination: "doc:tarwin/arch/rv64/debug-triggers")

        DocLink(title: "rv64 performance counters (`tarwin/arch/rv64/performance-counters`) — `tarwin-arch-rv64/PerformanceCounters.swift`.", destination: "doc:tarwin/arch/rv64/performance-counters")

        DocLink(title: "rv64 pointer masking (`tarwin/arch/rv64/pointer-masking`) — `tarwin-arch-rv64/PointerMasking.swift`.", destination: "doc:tarwin/arch/rv64/pointer-masking")

        DocLink(title: "rv64 supervisor-domain memory protection (`tarwin/arch/rv64/supervisor-domains`) — `tarwin-arch-rv64/SupervisorDomains.swift`.", destination: "doc:tarwin/arch/rv64/supervisor-domains")

        DocLink(title: "rv64 later profile extensions (`tarwin/arch/rv64/later-profile-extensions`) — `tarwin-arch-rv64/LaterProfileExtensions.swift`.", destination: "doc:tarwin/arch/rv64/later-profile-extensions")

        DocText("x64 architecture port").docHeading(2).tocID("catalogue-tarwin-arch-x64")

        DocLink(title: "Tarwin x64 architecture port (`tarwin/arch-x64`) — `tarwin-arch-x64/X64ArchitectureOverview.swift`.", destination: "doc:tarwin/arch-x64")

        DocLink(title: "x64 instruction-cache publication (`tarwin/arch-x64/instruction-cache`) — `tarwin-arch-x64/X64InstructionCacheGuide.swift`.", destination: "doc:tarwin/arch-x64/instruction-cache")

        DocLink(title: "x64 cache maintenance (`tarwin/arch-x64/cache-maintenance`) — `tarwin-arch-x64/X64CacheMaintenanceGuide.swift`.", destination: "doc:tarwin/arch-x64/cache-maintenance")

        DocLink(title: "x64 retired-instruction meter (`tarwin/arch-x64/instruction-meter`) — `tarwin-arch-x64/X64InstructionMeterGuide.swift`.", destination: "doc:tarwin/arch-x64/instruction-meter")

        DocLink(title: "x64 native-probe machine boundary (`tarwin/arch-x64/native-probes`) — `tarwin-arch-x64/X64NativeProbeGuide.swift`.", destination: "doc:tarwin/arch-x64/native-probes")

        DocLink(title: "x64 counters, stop stacks and translation evidence (`tarwin/arch-x64/counters-stacks-evidence`) — `tarwin-arch-x64/X64CounterStacksEvidenceGuide.swift`.", destination: "doc:tarwin/arch-x64/counters-stacks-evidence")

        DocLink(title: "x64 confidential computing evidence (`tarwin/arch-x64/confidential-computing`) — `tarwin-arch-x64/X64ConfidentialComputingGuide.swift`.", destination: "doc:tarwin/arch-x64/confidential-computing")

        DocLink(title: "x64 virtualization activation (`tarwin/arch-x64/virtualization-activation`) — `tarwin-arch-x64/X64VirtualizationActivationGuide.swift`.", destination: "doc:tarwin/arch-x64/virtualization-activation")

        DocLink(title: "x64 memory types and PAT publication (`tarwin/arch-x64/memory-types`) — `tarwin-arch-x64/X64MemoryTypeGuide.swift`.", destination: "doc:tarwin/arch-x64/memory-types")

        DocLink(title: "x64 call-chain capture (`tarwin/arch-x64/call-chain-capture`) — `tarwin-arch-x64/X64CallChainCaptureGuide.swift`.", destination: "doc:tarwin/arch-x64/call-chain-capture")

        DocLink(title: "x64 frequency control (`tarwin/arch-x64/frequency-control`) — `tarwin-arch-x64/X64FrequencyControlGuide.swift`.", destination: "doc:tarwin/arch-x64/frequency-control")

        DocLink(title: "x64 I/O permissions (`tarwin/arch-x64/io-permissions`) — `tarwin-arch-x64/X64IOPermissionsGuide.swift`.", destination: "doc:tarwin/arch-x64/io-permissions")

        DocLink(title: "x64 device interrupt vectors (`tarwin/arch-x64/device-interrupt-vectors`) — `tarwin-arch-x64/X64DeviceInterruptVectorGuide.swift`.", destination: "doc:tarwin/arch-x64/device-interrupt-vectors")

        DocLink(title: "x64 nested virtualization evidence (`tarwin/arch-x64/nested-virtualization`) — `tarwin-arch-x64/X64NestedVirtualizationGuide.swift`.", destination: "doc:tarwin/arch-x64/nested-virtualization")

        DocLink(title: "x64 VT-d device isolation (`tarwin/arch-x64/vtd-isolation`) — `tarwin-arch-x64/X64VtdIsolationGuide.swift`.", destination: "doc:tarwin/arch-x64/vtd-isolation")

        DocLink(title: "x64 AMD-Vi device isolation (`tarwin/arch-x64/amdvi-isolation`) — `tarwin-arch-x64/X64AmdViIsolationGuide.swift`.", destination: "doc:tarwin/arch-x64/amdvi-isolation")

        DocLink(title: "x64 processor feature evidence (`tarwin/arch-x64/processor-feature-evidence`) — `tarwin-arch-x64/X64ProcessorFeatureEvidenceGuide.swift`.", destination: "doc:tarwin/arch-x64/processor-feature-evidence")

        DocLink(title: "x64 processor address-width evidence (`tarwin/arch-x64/processor-widths`) — `tarwin-arch-x64/X64ProcessorWidthEvidenceGuide.swift`.", destination: "doc:tarwin/arch-x64/processor-widths")

        DocLink(title: "x64 trap frames and user resume (`tarwin/arch-x64/trap-frames`) — `tarwin-arch-x64/X64TrapFrameGuide.swift`.", destination: "doc:tarwin/arch-x64/trap-frames")

        DocLink(title: "x64 processor topology evidence (`tarwin/arch-x64/processor-topology`) — `tarwin-arch-x64/X64ProcessorTopologyGuide.swift`.", destination: "doc:tarwin/arch-x64/processor-topology")

        DocText("Tarwin block pages").docHeading(2).tocID("catalogue-tarwin-block")

        DocLink(title: "Tarwin block storage architecture (`tarwin/block/architecture`) — `tarwin-block/Architecture.swift`.", destination: "doc:tarwin/block/architecture")

        DocLink(title: "Tarwin block QoS and kernel ports (`tarwin/block/qos-kernel-ports`) — `tarwin-block/QosAndKernelPorts.swift`.", destination: "doc:tarwin/block/qos-kernel-ports")

        DocText("DeviceKit and device access").docHeading(2).tocID("catalogue-tarwin-device")

        DocLink(title: "Tarwin device subsystem (`tarwin/device`) — `tarwin-device/Index.swift`.", destination: "doc:tarwin/device")

        DocLink(title: "Tarwin device access (`tarwin/device/access`) — `tarwin-device/DeviceAccess.swift`.", destination: "doc:tarwin/device/access")

        DocLink(title: "Device hot-plug reconciliation (`tarwin/device/hotplug`) — `tarwin-device/Hotplug.swift`.", destination: "doc:tarwin/device/hotplug")

        DocLink(title: "DeviceKit kernel side (`tarwin/device/kernel`) — `tarwin-device/KernelSide.swift`.", destination: "doc:tarwin/device/kernel")

        DocLink(title: "Transparent driver restart (`tarwin/device/restart`) — `tarwin-device/Restart.swift`.", destination: "doc:tarwin/device/restart")

        DocText("GPU and acceleration").docHeading(2).tocID("catalogue-tarwin-gpu")

        DocLink(title: "Tarwin GPU and acceleration (`tarwin/gpu`) — `tarwin-gpu/GpuAndAcceleration.swift`.", destination: "doc:tarwin/gpu")

        DocLink(title: "GPU contexts, resources and programs (`tarwin/gpu/contexts-objects`) — `tarwin-gpu/ContextsResourcesPrograms.swift`.", destination: "doc:tarwin/gpu/contexts-objects")

        DocLink(title: "GPU fences and doorbells (`tarwin/gpu/fences-doorbells`) — `tarwin-gpu/FencesAndDoorbells.swift`.", destination: "doc:tarwin/gpu/fences-doorbells")

        DocLink(title: "GPU memory charging and apertures (`tarwin/gpu/memory`) — `tarwin-gpu/MemoryChargingAndApertures.swift`.", destination: "doc:tarwin/gpu/memory")

        DocLink(title: "GPU submission and queues (`tarwin/gpu/queues`) — `tarwin-gpu/QueuesAndSubmission.swift`.", destination: "doc:tarwin/gpu/queues")

        DocLink(title: "GPU kernel composition (`tarwin/gpu/kernel-composition`) — `tarwin-gpu/KernelComposition.swift`.", destination: "doc:tarwin/gpu/kernel-composition")

        DocLink(title: "GPU observability and debugging (`tarwin/gpu/observability`) — `tarwin-gpu/ObservabilityAndDebugging.swift`.", destination: "doc:tarwin/gpu/observability")

        DocText("Hypervisor").docHeading(2).tocID("catalogue-tarwin-hv")

        DocLink(title: "Tarwin hypervisor object and admission model (`tarwin/hv/model`) — `tarwin-hv/HypervisorModel.swift`.", destination: "doc:tarwin/hv/model")

        DocLink(title: "Tarwin nested virtualization architecture (`tarwin/hv/nested`) — `tarwin-hv/NestedVirtualization.swift`.", destination: "doc:tarwin/hv/nested")

        DocLink(title: "Tarwin aarch64 virtual CPU run path (`tarwin/hv/arm-run-path`) — `tarwin-hv/ArmRunPath.swift`.", destination: "doc:tarwin/hv/arm-run-path")

        DocLink(title: "Tarwin rv64 virtual CPU run path (`tarwin/hv/rv-run-path`) — `tarwin-hv/RVRunPath.swift`.", destination: "doc:tarwin/hv/rv-run-path")

        DocLink(title: "Tarwin confidential guest lifecycle and attestation (`tarwin/hv/confidential`) — `tarwin-hv/ConfidentialGuests.swift`.", destination: "doc:tarwin/hv/confidential")

        DocLink(title: "Tarwin virtual-CPU context and migration state (`tarwin/hv/context`) — `tarwin-hv/ContextStates.swift`.", destination: "doc:tarwin/hv/context")

        DocLink(title: "Tarwin guest physical address spaces (`tarwin/hv/guest-address-spaces`) — `tarwin-hv/GuestAddressSpaces.swift`.", destination: "doc:tarwin/hv/guest-address-spaces")

        DocLink(title: "Tarwin x64 virtual CPU run paths (`tarwin/hv/x64-run-path`) — `tarwin-hv/X64RunPath.swift`.", destination: "doc:tarwin/hv/x64-run-path")

        DocText("Images and boot artifacts").docHeading(2).tocID("catalogue-tarwin-image")

        DocLink(title: "Tarwin image and boot artifacts (`tarwin/image`) — `tarwin-image/TarwinImageDocumentation.swift`.", destination: "doc:tarwin/image")

        DocLink(title: "Boot-set composition and signing (`tarwin/image/composition`) — `tarwin-image/BootSetComposition.swift`.", destination: "doc:tarwin/image/composition")

        DocLink(title: "Kernel image memory model (`tarwin/image/kernel-memory-model`) — `tarwin-image/KernelMemoryModel.swift`.", destination: "doc:tarwin/image/kernel-memory-model")

        DocLink(title: "Boot options and kernel handoff (`tarwin/image/boot-options`) — `tarwin-image/BootOptionsHandoff.swift`.", destination: "doc:tarwin/image/boot-options")

        DocLink(title: "Tarwin native image format (`tarwin/image/format`) — `tarwin-image/NativeImageFormat.swift`.", destination: "doc:tarwin/image/format")

        DocLink(title: "Tarwin artifact verification pipeline (`tarwin/image/verification`) — `tarwin-image/ArtifactVerification.swift`.", destination: "doc:tarwin/image/verification")

        DocLink(title: "Device-tree overlay staging (`tarwin/image/device-tree-overlay-staging`) — `tarwin-image/DeviceTreeOverlayStaging.swift`.", destination: "doc:tarwin/image/device-tree-overlay-staging")

        DocLink(title: "Machine and execution admission (`tarwin/image/machine-admission`) — `tarwin-image/MachineAdmission.swift`.", destination: "doc:tarwin/image/machine-admission")

        DocLink(title: "Measured-boot staging evidence (`tarwin/image/staged-measurement`) — `tarwin-image/MeasuredBootStaging.swift`.", destination: "doc:tarwin/image/staged-measurement")

        DocLink(title: "Native image conversion (`tarwin/image/conversion`) — `tarwin-image/NativeImageConversion.swift`.", destination: "doc:tarwin/image/conversion")

        DocLink(title: "tarwin-image (`tarwin/image/operator-contract`) — `package-owned/ImageOperatorContract.swift`.", destination: "doc:tarwin/image/operator-contract")

        DocText("Inter-process communication").docHeading(2).tocID("catalogue-tarwin-ipc")

        DocLink(title: "Tarwin IPC (`tarwin/ipc`) — `tarwin-ipc/IPCOverview.swift`.", destination: "doc:tarwin/ipc")

        DocLink(title: "Tarwin IPC channels (`tarwin/ipc/channels`) — `tarwin-ipc/IPCChannels.swift`.", destination: "doc:tarwin/ipc/channels")

        DocLink(title: "The Tarwin IPC kernel composition (`tarwin/ipc/kernel`) — `tarwin-ipc/IPCKernelComposition.swift`.", destination: "doc:tarwin/ipc/kernel")

        DocLink(title: "Tarwin IPC large messages (`tarwin/ipc/large-messages`) — `tarwin-ipc/IPCLargeMessages.swift`.", destination: "doc:tarwin/ipc/large-messages")

        DocLink(title: "Tarwin IPC observers and timers (`tarwin/ipc/observers`) — `tarwin-ipc/IPCObserversAndTimers.swift`.", destination: "doc:tarwin/ipc/observers")

        DocLink(title: "Tarwin IPC ports and rings (`tarwin/ipc/ports-and-rings`) — `tarwin-ipc/IPCPortsAndRings.swift`.", destination: "doc:tarwin/ipc/ports-and-rings")

        DocLink(title: "The Tarwin IPC round-trip gate (`tarwin/ipc/round-trip`) — `tarwin-ipc/IPCRoundTrip.swift`.", destination: "doc:tarwin/ipc/round-trip")

        DocLink(title: "Tarwin kernel-started services (`tarwin/ipc/services`) — `tarwin-ipc/IPCServices.swift`.", destination: "doc:tarwin/ipc/services")

        DocLink(title: "Tarwin synchronous IPC (`tarwin/ipc/synchronous-calls`) — `tarwin-ipc/IPCSynchronousCalls.swift`.", destination: "doc:tarwin/ipc/synchronous-calls")

        DocText("Kernel core").docHeading(2).tocID("catalogue-kcore")

        DocLink(title: "kcore kernel primitives (`tarwin/kcore/primitives`) — `kcore/KernelCorePrimitives.swift`.", destination: "doc:tarwin/kcore/primitives")

        DocLink(title: "kcore synchronization (`tarwin/kcore/synchronization`) — `kcore/KernelCoreSynchronization.swift`.", destination: "doc:tarwin/kcore/synchronization")

        DocLink(title: "Swift kernel profile (`tarwin/kcore/kernel-profile`) — `kcore/SwiftKernelProfile.swift`.", destination: "doc:tarwin/kcore/kernel-profile")

        DocText("Tarwin loader pages").docHeading(2).tocID("catalogue-tarwin-loader")

        DocLink(title: "Tarwin native image wire format (`tarwin/loader/image-wire`) — `tarwin-loader/ImageWireFormat.swift`.", destination: "doc:tarwin/loader/image-wire")

        DocLink(title: "Tarwin image integrity and paging proofs (`tarwin/loader/integrity`) — `tarwin-loader/ImageIntegrity.swift`.", destination: "doc:tarwin/loader/integrity")

        DocLink(title: "Tarwin sealed-code integrity (`tarwin/loader/sealed-code-integrity`) — `tarwin-loader/SealedCodeIntegrity.swift`.", destination: "doc:tarwin/loader/sealed-code-integrity")

        DocLink(title: "Tarwin certificate chain verification (`tarwin/loader/certificate-chain-verification`) — `tarwin-loader/CertificateChainVerification.swift`.", destination: "doc:tarwin/loader/certificate-chain-verification")

        DocLink(title: "Tarwin process closure loading (`tarwin/loader/process-closure-loading`) — `tarwin-loader/ProcessClosureLoading.swift`.", destination: "doc:tarwin/loader/process-closure-loading")

        DocLink(title: "Tarwin process startup (`tarwin/loader/process-startup`) — `tarwin-loader/ProcessStartup.swift`.", destination: "doc:tarwin/loader/process-startup")

        DocText("Memory management").docHeading(2).tocID("catalogue-tarwin-mm")

        DocLink(title: "Tarwin memory management (`tarwin/memory`) — `tarwin-mm/MemoryManagement.swift`.", destination: "doc:tarwin/memory")

        DocLink(title: "Tarwin reclaim pressure passes (`tarwin/memory/reclaim-pressure`) — `tarwin-mm/ReclaimPressure.swift`.", destination: "doc:tarwin/memory/reclaim-pressure")

        DocLink(title: "Tarwin compressed backing formats (`tarwin/memory/compressed-backing`) — `tarwin-mm/CompressedBacking.swift`.", destination: "doc:tarwin/memory/compressed-backing")

        DocLink(title: "Tarwin kernel address space (`tarwin/memory/kernel-address-space`) — `tarwin-mm/KernelAddressSpace.swift`.", destination: "doc:tarwin/memory/kernel-address-space")

        DocLink(title: "Tarwin memory-error retirement (`tarwin/memory/error-retirement`) — `tarwin-mm/MemoryErrorRetirement.swift`.", destination: "doc:tarwin/memory/error-retirement")

        DocText("Networking").docHeading(2).tocID("catalogue-tarwin-net")

        DocLink(title: "Tarwin network architecture (`tarwin/net/architecture`) — `tarwin-net/NetworkingArchitecture.swift`.", destination: "doc:tarwin/net/architecture")

        DocLink(title: "Hosted Tarwin networking (`tarwin/net/hosted`) — `tarwin-net/HostedComposition.swift`.", destination: "doc:tarwin/net/hosted")

        DocLink(title: "Tarwin transport protocols (`tarwin/net/transport`) — `tarwin-net/TransportProtocols.swift`.", destination: "doc:tarwin/net/transport")

        DocLink(title: "TCP Fast Open (`tarwin/net/tcp-fast-open`) — `tarwin-net/TcpFastOpen.swift`.", destination: "doc:tarwin/net/tcp-fast-open")

        DocText("Objects, handles and rights").docHeading(2).tocID("catalogue-tarwin-object")

        DocLink(title: "Tarwin handles and rights (`tarwin/object-handles`) — `tarwin-object/HandlesAndRights.swift`.", destination: "doc:tarwin/object-handles")

        DocLink(title: "Tarwin objects, signals and lifetime (`tarwin/object-model`) — `tarwin-object/ObjectModel.swift`.", destination: "doc:tarwin/object-model")

        DocLink(title: "Tarwin revocation and exact cancellation (`tarwin/object-revocation`) — `tarwin-object/Revocation.swift`.", destination: "doc:tarwin/object-revocation")

        DocLink(title: "Tarwin Ring objects (`tarwin/object-rings`) — `tarwin-object/RingObjects.swift`.", destination: "doc:tarwin/object-rings")

        DocLink(title: "Tarwin jobs, processes and threads (`tarwin/object-jobs`) — `tarwin-object/JobsAndProcesses.swift`.", destination: "doc:tarwin/object-jobs")

        DocLink(title: "Tarwin resources and entitlements (`tarwin/object-resources`) — `tarwin-object/ResourcesAndEntitlements.swift`.", destination: "doc:tarwin/object-resources")

        DocLink(title: "Tarwin exceptions, events and object information (`tarwin/object-exceptions-events-info`) — `tarwin-object/ExceptionsEventsAndInfo.swift`.", destination: "doc:tarwin/object-exceptions-events-info")

        DocText("Panics, watchdogs and recovery").docHeading(2).tocID("catalogue-tarwin-panic")

        DocLink(title: "Tarwin panic architecture (`tarwin/panic/architecture`) — `tarwin-panic/PanicArchitecture.swift`.", destination: "doc:tarwin/panic/architecture")

        DocLink(title: "Critical-service supervision (`tarwin/panic/critical-services`) — `tarwin-panic/CriticalServiceSupervision.swift`.", destination: "doc:tarwin/panic/critical-services")

        DocLink(title: "Tarwin recovery operations (`tarwin/panic/recovery`) — `tarwin-panic/RecoveryOperations.swift`.", destination: "doc:tarwin/panic/recovery")

        DocLink(title: "Tarwin panic and recovery validation (`tarwin/panic/validation`) — `tarwin-panic/RecoveryValidation.swift`.", destination: "doc:tarwin/panic/validation")

        DocLink(title: "Tarwin recovery cable (`tarwin/panic/recovery-cable`) — `tarwin-panic/RecoveryCable.swift`.", destination: "doc:tarwin/panic/recovery-cable")

        DocLink(title: "tarwin-panic (`tarwin/panic/operator-contract`) — `package-owned/PanicRecoveryOperatorContract.swift`.", destination: "doc:tarwin/panic/operator-contract")

        DocLink(title: "Tarwin watchdog and lockup supervision (`tarwin/panic/watchdog-supervision`) — `tarwin-panic/WatchdogSupervision.swift`.", destination: "doc:tarwin/panic/watchdog-supervision")

        DocText("Tarwin power pages").docHeading(2).tocID("catalogue-tarwin-power")

        DocLink(title: "Tarwin power architecture (`tarwin/power/architecture`) — `tarwin-power/PowerArchitecture.swift`.", destination: "doc:tarwin/power/architecture")

        DocLink(title: "Energy, clocks and firmware power (`tarwin/power/energy-clocks`) — `tarwin-power/EnergyClocks.swift`.", destination: "doc:tarwin/power/energy-clocks")

        DocLink(title: "Suspend and wake (`tarwin/power/suspend-wake`) — `tarwin-power/SuspendWake.swift`.", destination: "doc:tarwin/power/suspend-wake")

        DocLink(title: "Thermal zones and frequency (`tarwin/power/thermal-frequency`) — `tarwin-power/ThermalFrequency.swift`.", destination: "doc:tarwin/power/thermal-frequency")

        DocLink(title: "Firmware system power (`tarwin/power/firmware-system-power`) — `tarwin-power/FirmwareSystemPower.swift`.", destination: "doc:tarwin/power/firmware-system-power")

        DocText("Probes").docHeading(2).tocID("catalogue-tarwin-probe")

        DocLink(title: "Tarwin probe kernel integration (`tarwin/probes/kernel-integration`) — `tarwin-probe/KernelIntegration.swift`.", destination: "doc:tarwin/probes/kernel-integration")

        DocLink(title: "Tarwin signed probe pipeline (`tarwin/probes/signed-pipeline`) — `tarwin-probe/SignedProbePipeline.swift`.", destination: "doc:tarwin/probes/signed-pipeline")

        DocLink(title: "Tarwin probe verification and trust (`tarwin/probes/verification-trust`) — `tarwin-probe/VerificationAndTrust.swift`.", destination: "doc:tarwin/probes/verification-trust")

        DocText("Scheduling").docHeading(2).tocID("catalogue-tarwin-sched")

        DocLink(title: "Tarwin scheduler architecture (`tarwin/sched`) — `tarwin-sched/SchedulerArchitecture.swift`.", destination: "doc:tarwin/sched")

        DocLink(title: "Tarwin scheduler kernel composition (`tarwin/sched/kernel`) — `tarwin-sched/KernelComposition.swift`.", destination: "doc:tarwin/sched/kernel")

        DocLink(title: "Tarwin scheduling placement and energy (`tarwin/sched/placement-energy`) — `tarwin-sched/PlacementEnergy.swift`.", destination: "doc:tarwin/sched/placement-energy")

        DocLink(title: "Tarwin scheduler ports and validation (`tarwin/sched/ports-validation`) — `tarwin-sched/PortsValidation.swift`.", destination: "doc:tarwin/sched/ports-validation")

        DocLink(title: "Tarwin scheduler idle ports (`tarwin/sched/idle-ports`) — `tarwin-sched/IdlePorts.swift`.", destination: "doc:tarwin/sched/idle-ports")

        DocText("Security").docHeading(2).tocID("catalogue-tarwin-security")

        DocLink(title: "Tarwin security architecture (`tarwin/security`) — `tarwin-security/SecurityArchitecture.swift`.", destination: "doc:tarwin/security")

        DocText("Synchronization").docHeading(2).tocID("catalogue-tarwin-sync")

        DocLink(title: "Tarwin synchronization architecture (`tarwin/sync/architecture`) — `tarwin-sync/SynchronizationArchitecture.swift`.", destination: "doc:tarwin/sync/architecture")

        DocLink(title: "Advanced Tarwin synchronization edges (`tarwin/sync/advanced`) — `tarwin-sync/AdvancedBlocking.swift`.", destination: "doc:tarwin/sync/advanced")

        DocLink(title: "Tarwin dynamic phase barriers (`tarwin/sync/dynamic-phases`) — `tarwin-sync/DynamicPhases.swift`.", destination: "doc:tarwin/sync/dynamic-phases")

        DocLink(title: "Tarwin work groups (`tarwin/sync/work-groups`) — `tarwin-sync/WorkGroups.swift`.", destination: "doc:tarwin/sync/work-groups")

        DocLink(title: "Tarwin lock-free word rings (`tarwin/sync/lock-free-rings`) — `tarwin-sync/LockFreeRings.swift`.", destination: "doc:tarwin/sync/lock-free-rings")

        DocLink(title: "Tarwin queued spinlocks (`tarwin/sync/queued-spinlocks`) — `tarwin-sync/QueuedSpinLocks.swift`.", destination: "doc:tarwin/sync/queued-spinlocks")

        DocLink(title: "Tarwin epoch publication (`tarwin/sync/epoch-publication`) — `tarwin-sync/EpochPublications.swift`.", destination: "doc:tarwin/sync/epoch-publication")

        DocLink(title: "Tarwin epoch reclamation (`tarwin/sync/epoch-reclamation`) — `tarwin-sync/EpochReclamation.swift`.", destination: "doc:tarwin/sync/epoch-reclamation")

        DocLink(title: "Tarwin lock-order validation (`tarwin/sync/lock-order-validation`) — `tarwin-sync/LockOrderValidation.swift`.", destination: "doc:tarwin/sync/lock-order-validation")

        DocLink(title: "Tarwin sequence locks (`tarwin/sync/sequence-locks`) — `tarwin-sync/SequenceLocks.swift`.", destination: "doc:tarwin/sync/sequence-locks")

        DocLink(title: "Tarwin sleeping kernel locks (`tarwin/sync/sleeping-locks`) — `tarwin-sync/SleepingKernelLocks.swift`.", destination: "doc:tarwin/sync/sleeping-locks")

        DocLink(title: "Tarwin translation shootdowns (`tarwin/sync/translation-shootdowns`) — `tarwin-sync/TranslationShootdowns.swift`.", destination: "doc:tarwin/sync/translation-shootdowns")

        DocLink(title: "Tarwin wait on address (`tarwin/sync/wait-on-address`) — `tarwin-sync/WaitOnAddress.swift`.", destination: "doc:tarwin/sync/wait-on-address")

        DocText("System calls").docHeading(2).tocID("catalogue-tarwin-syscall")

        DocLink(title: "Tarwin channel system calls (`tarwin/syscall/channels`) — `tarwin-syscall/ChannelCallsGuide.swift`.", destination: "doc:tarwin/syscall/channels")

        DocLink(title: "Tarwin system-call dispatch (`tarwin/syscall/dispatch`) — `tarwin-syscall/SyscallDispatchGuide.swift`.", destination: "doc:tarwin/syscall/dispatch")

        DocLink(title: "Tarwin launch and diagnostics (`tarwin/syscall/launch-diagnostics`) — `tarwin-syscall/LaunchDiagnosticsGuide.swift`.", destination: "doc:tarwin/syscall/launch-diagnostics")

        DocLink(title: "Tarwin exception control (`tarwin/syscall/exception-control`) — `tarwin-syscall/ExceptionControlGuide.swift`.", destination: "doc:tarwin/syscall/exception-control")

        DocLink(title: "Tarwin streams and work intervals (`tarwin/syscall/streams-work-intervals`) — `tarwin-syscall/StreamWorkIntervalGuide.swift`.", destination: "doc:tarwin/syscall/streams-work-intervals")

        DocLink(title: "Tarwin blocking-call edges (`tarwin/syscall/blocking-restart`) — `tarwin-syscall/BlockingRestartGuide.swift`.", destination: "doc:tarwin/syscall/blocking-restart")

        DocLink(title: "Tarwin system crash report store (`tarwin/syscall/crash-report-store`) — `tarwin-syscall/CrashReportStoreGuide.swift`.", destination: "doc:tarwin/syscall/crash-report-store")

        DocLink(title: "Tarwin fault joins (`tarwin/syscall/fault-join`) — `tarwin-syscall/FaultJoinGuide.swift`.", destination: "doc:tarwin/syscall/fault-join")

        DocLink(title: "Tarwin user copy and first entry (`tarwin/syscall/user-copy-first-entry`) — `tarwin-syscall/UserCopyFirstEntryGuide.swift`.", destination: "doc:tarwin/syscall/user-copy-first-entry")

        DocLink(title: "Tarwin wait donation (`tarwin/syscall/wait-donation`) — `tarwin-syscall/WaitDonationGuide.swift`.", destination: "doc:tarwin/syscall/wait-donation")

        DocText("Tasks and threads").docHeading(2).tocID("catalogue-tarwin-task")

        DocLink(title: "Job policy lifecycle (`tarwin/task/job-policy-lifecycle`) — `tarwin-task/JobPolicyLifecycle.swift`.", destination: "doc:tarwin/task/job-policy-lifecycle")

        DocLink(title: "Thread execution registry (`tarwin/task/thread-execution-registry`) — `tarwin-task/ThreadExecutionRegistry.swift`.", destination: "doc:tarwin/task/thread-execution-registry")

        DocLink(title: "Thread creation geometry and machine context (`tarwin/task/thread-creation-geometry`) — `tarwin-task/ThreadCreationGeometry.swift`.", destination: "doc:tarwin/task/thread-creation-geometry")

        DocLink(title: "Process execution lifecycle (`tarwin/task/process-execution-lifecycle`) — `tarwin-task/ProcessExecutionLifecycle.swift`.", destination: "doc:tarwin/task/process-execution-lifecycle")

        DocLink(title: "Process shadow-stack configuration (`tarwin/task/process-shadow-stack-configuration`) — `tarwin-task/ProcessShadowStackConfiguration.swift`.", destination: "doc:tarwin/task/process-shadow-stack-configuration")

        DocLink(title: "Exception backtrace capture (`tarwin/task/exception-backtrace-capture`) — `tarwin-task/ExceptionBacktraceCapture.swift`.", destination: "doc:tarwin/task/exception-backtrace-capture")

        DocLink(title: "Exception delivery lifecycle (`tarwin/task/exception-delivery-lifecycle`) — `tarwin-task/ExceptionDeliveryLifecycle.swift`.", destination: "doc:tarwin/task/exception-delivery-lifecycle")

        DocLink(title: "Job freeze execution (`tarwin/task/job-freeze-execution`) — `tarwin-task/JobFreezeExecution.swift`.", destination: "doc:tarwin/task/job-freeze-execution")

        DocLink(title: "Job termination lifecycle (`tarwin/task/job-termination-lifecycle`) — `tarwin-task/JobTerminationLifecycle.swift`.", destination: "doc:tarwin/task/job-termination-lifecycle")

        DocLink(title: "Exception message wire contract (`tarwin/task/exception-message-wire`) — `tarwin-task/ExceptionMessageWire.swift`.", destination: "doc:tarwin/task/exception-message-wire")

        DocLink(title: "Exception register projection (`tarwin/task/exception-register-projection`) — `tarwin-task/ExceptionRegisterProjection.swift`.", destination: "doc:tarwin/task/exception-register-projection")

        DocLink(title: "Job table structure (`tarwin/task/job-table-structure`) — `tarwin-task/JobTableStructure.swift`.", destination: "doc:tarwin/task/job-table-structure")

        DocLink(title: "Process creation options (`tarwin/task/process-create-options`) — `tarwin-task/ProcessCreateOptions.swift`.", destination: "doc:tarwin/task/process-create-options")

        DocLink(title: "Process launch contract (`tarwin/task/process-launch-contract`) — `tarwin-task/ProcessLaunchContract.swift`.", destination: "doc:tarwin/task/process-launch-contract")

        DocLink(title: "Process launch options (`tarwin/task/process-launch-options`) — `tarwin-task/ProcessLaunchOptions.swift`.", destination: "doc:tarwin/task/process-launch-options")

        DocLink(title: "Process stop-watch lifecycle (`tarwin/task/process-stop-watch-lifecycle`) — `tarwin-task/ProcessStopWatchLifecycle.swift`.", destination: "doc:tarwin/task/process-stop-watch-lifecycle")

        DocLink(title: "Process termination contract (`tarwin/task/process-termination-contract`) — `tarwin-task/ProcessTerminationContract.swift`.", destination: "doc:tarwin/task/process-termination-contract")

        DocLink(title: "Startup message contract (`tarwin/task/startup-message-contract`) — `tarwin-task/StartupMessageContract.swift`.", destination: "doc:tarwin/task/startup-message-contract")

        DocLink(title: "Task lifecycle composition (`tarwin/task/task-lifecycle-composition`) — `tarwin-task/TaskLifecycleComposition.swift`.", destination: "doc:tarwin/task/task-lifecycle-composition")

        DocLink(title: "Thread resource teardown (`tarwin/task/thread-resource-teardown`) — `tarwin-task/ThreadResourceReclaim.swift`.", destination: "doc:tarwin/task/thread-resource-teardown")

        DocText("Time and timers").docHeading(2).tocID("catalogue-tarwin-time")

        DocLink(title: "Tarwin time architecture (`tarwin/time/architecture`) — `tarwin-time/TimeArchitecture.swift`.", destination: "doc:tarwin/time/architecture")

        DocLink(title: "Tarwin deep timers (`tarwin/time/deep-timers`) — `tarwin-time/DeepTimerArchitecture.swift`.", destination: "doc:tarwin/time/deep-timers")

        DocLink(title: "Tarwin paravirtual timekeeping (`tarwin/time/paravirtual`) — `tarwin-time/ParavirtualTimekeeping.swift`.", destination: "doc:tarwin/time/paravirtual")

        DocText("Observability and tracing").docHeading(2).tocID("catalogue-tarwin-trace")

        DocLink(title: "Tarwin observability and tracing (`tarwin/trace`) — `tarwin-trace/TraceIndex.swift`.", destination: "doc:tarwin/trace")

        DocLink(title: "Tarwin observability architecture (`tarwin/trace/architecture`) — `tarwin-trace/TraceArchitecture.swift`.", destination: "doc:tarwin/trace/architecture")

        DocLink(title: "Counters, sampling and Perfetto export (`tarwin/trace/counters-export`) — `tarwin-trace/TraceCountersExport.swift`.", destination: "doc:tarwin/trace/counters-export")

        DocLink(title: "Panic recovery, dumps and remote debugging (`tarwin/trace/debug-recovery`) — `tarwin-trace/TraceDebugRecovery.swift`.", destination: "doc:tarwin/trace/debug-recovery")

        DocLink(title: "Tarwin trace wire formats (`tarwin/trace/wire-formats`) — `tarwin-trace/TraceWireFormats.swift`.", destination: "doc:tarwin/trace/wire-formats")

        DocLink(title: "Tarwin system logger (`tarwin/trace/logger`) — `tarwin-trace/TraceLogger.swift`.", destination: "doc:tarwin/trace/logger")

        DocText("Updates and soft reboot").docHeading(2).tocID("catalogue-tarwin-update")

        DocLink(title: "Tarwin live activation (`tarwin/update/live-activation`) — `tarwin-update/LiveActivation.swift`.", destination: "doc:tarwin/update/live-activation")

        DocLink(title: "Tarwin soft reboot and trampoline (`tarwin/update/soft-reboot`) — `tarwin-update/SoftReboot.swift`.", destination: "doc:tarwin/update/soft-reboot")

        DocLink(title: "Tarwin update trains (`tarwin/update/trains`) — `tarwin-update/UpdateTrains.swift`.", destination: "doc:tarwin/update/trains")

        DocLink(title: "tarwin-update (`tarwin/update/operator-contract`) — `package-owned/UpdateOperatorContract.swift`.", destination: "doc:tarwin/update/operator-contract")

        DocText("TRFS storage").docHeading(2).tocID("catalogue-trfs")

        DocLink(title: "TRFS storage (`tarwin/trfs`) — `trfs/TrfsDocumentationIndex.swift`.", destination: "doc:tarwin/trfs")

        DocLink(title: "TRFS architecture (`tarwin/trfs/architecture`) — `trfs/Architecture.swift`.", destination: "doc:tarwin/trfs/architecture")

        DocLink(title: "TRFS encryption and block devices (`tarwin/trfs/block-encryption`) — `trfs/BlockEncryption.swift`.", destination: "doc:tarwin/trfs/block-encryption")

        DocLink(title: "TRFS on-disk format and recovery (`tarwin/trfs/format`) — `trfs/Format.swift`.", destination: "doc:tarwin/trfs/format")

        DocLink(title: "TRFS kernel objects and memory (`tarwin/trfs/kernel-objects`) — `trfs/KernelObjects.swift`.", destination: "doc:tarwin/trfs/kernel-objects")

        DocLink(title: "TRFS server volumes and removable media (`tarwin/trfs/server-volumes`) — `trfs/ServerVolumes.swift`.", destination: "doc:tarwin/trfs/server-volumes")

        DocLink(title: "TRFS validation and scale evidence (`tarwin/trfs/validation`) — `trfs/Validation.swift`.", destination: "doc:tarwin/trfs/validation")

        DocText("Reference virtual machine monitor").docHeading(2).tocID("catalogue-tvmm")

        DocLink(title: "TVMM architecture (`tarwin/tvmm/architecture`) — `tvmm/TVMMArchitecture.swift`.", destination: "doc:tarwin/tvmm/architecture")

        DocLink(title: "TVMM measured boot (`tarwin/tvmm/measured-boot`) — `tvmm/TVMMMeasuredBoot.swift`.", destination: "doc:tarwin/tvmm/measured-boot")

        DocLink(title: "TVMM snapshots and migration state (`tarwin/tvmm/snapshots`) — `tvmm/TVMMSnapshots.swift`.", destination: "doc:tarwin/tvmm/snapshots")

        DocLink(title: "TVMM migration security (`tarwin/tvmm/migration-security`) — `tvmm/TVMMMigrationSecurity.swift`.", destination: "doc:tarwin/tvmm/migration-security")

        DocLink(title: "TVMM host services (`tarwin/tvmm/host-services`) — `tvmm/TVMMHostServices.swift`.", destination: "doc:tarwin/tvmm/host-services")

        DocLink(title: "TVMM live migration (`tarwin/tvmm/live-migration`) — `tvmm/TVMMLiveMigration.swift`.", destination: "doc:tarwin/tvmm/live-migration")

        DocLink(title: "TVMM network address translation (`tarwin/tvmm/nat`) — `tvmm/TVMMNat.swift`.", destination: "doc:tarwin/tvmm/nat")

        DocText("Package-owned architecture, wire and decision-source conversions").docHeading(2).tocID("catalogue-package-owned-source-contracts")

        DocLink(title: "Tarwin changes (`tarwin/changes`) — `package-owned/TarwinChangeHistory.swift`.", destination: "doc:tarwin/changes")

        DocLink(title: "Proposed decisions for the train ledger (`tarwin/boot/package-decision-proposals`) — `package-owned/TarwinBootPackageDecisionProposals.swift`.", destination: "doc:tarwin/boot/package-decision-proposals")

        DocLink(title: "MosaicDisplay 1 — paravirtual presentation on Tarwin (`tarwin/gpu/mosaic-display-paravirtual-presentation`) — `package-owned/MosaicDisplayParavirtualPresentation.swift`.", destination: "doc:tarwin/gpu/mosaic-display-paravirtual-presentation")

        DocLink(title: "Tarwin native image v1 — producer, signer and loader contract (`tarwin/loader/native-image-wire-source-contract`) — `package-owned/NativeImageWireSourceContract.swift`.", destination: "doc:tarwin/loader/native-image-wire-source-contract")

        DocLink(title: "Executable page integrity (`tarwin/loader/executable-page-integrity-source-contract`) — `package-owned/ExecutablePageIntegritySourceContract.swift`.", destination: "doc:tarwin/loader/executable-page-integrity-source-contract")

        DocLink(title: "tarwin-net composition layer — skeleton design (`tarwin/net/composition-layer-source-contract`) — `package-owned/TarwinNetCompositionLayerSourceContract.swift`.", destination: "doc:tarwin/net/composition-layer-source-contract")

        DocLink(title: "tarwin-net worker composition — design (`tarwin/net/worker-composition-source-contract`) — `package-owned/TarwinNetWorkerCompositionSourceContract.swift`.", destination: "doc:tarwin/net/worker-composition-source-contract")

        DocLink(title: "Object type decisions proposed for the train log (`tarwin/object/package-decision-proposals`) — `package-owned/TarwinObjectPackageDecisionProposals.swift`.", destination: "doc:tarwin/object/package-decision-proposals")

        DocLink(title: "Panic, watchdog and recovery implementation decisions (`tarwin/panic/package-decision-proposals`) — `package-owned/TarwinPanicPackageDecisionProposals.swift`.", destination: "doc:tarwin/panic/package-decision-proposals")

        DocLink(title: "Power and thermal implementation decisions (`tarwin/power/package-decision-proposals`) — `package-owned/TarwinPowerPackageDecisionProposals.swift`.", destination: "doc:tarwin/power/package-decision-proposals")

        DocLink(title: "tarwin-probe implementation decisions (`tarwin/probe/package-decision-proposals`) — `package-owned/TarwinProbePackageDecisionProposals.swift`.", destination: "doc:tarwin/probe/package-decision-proposals")

        DocLink(title: "Security implementation decisions (`tarwin/security/package-decision-proposals`) — `package-owned/TarwinSecurityPackageDecisionProposals.swift`.", destination: "doc:tarwin/security/package-decision-proposals")

        DocLink(title: "Synchronization decisions proposed for the train log (`tarwin/sync/package-decision-proposals`) — `package-owned/TarwinSyncPackageDecisionProposals.swift`.", destination: "doc:tarwin/sync/package-decision-proposals")

        DocLink(title: "Execution decisions proposed for the train log (`tarwin/syscall/package-decision-proposals`) — `package-owned/TarwinSyscallPackageDecisionProposals.swift`.", destination: "doc:tarwin/syscall/package-decision-proposals")

        DocLink(title: "Task decisions proposed for the train log (`tarwin/task/package-decision-proposals`) — `package-owned/TarwinTaskPackageDecisionProposals.swift`.", destination: "doc:tarwin/task/package-decision-proposals")

        DocLink(title: "Time decisions proposed for the train log (`tarwin/time/package-decision-proposals`) — `package-owned/TarwinTimePackageDecisionProposals.swift`.", destination: "doc:tarwin/time/package-decision-proposals")

        DocLink(title: "tarwin-trace implementation decisions (`tarwin/trace/package-decision-proposals`) — `package-owned/TarwinTracePackageDecisionProposals.swift`.", destination: "doc:tarwin/trace/package-decision-proposals")

        DocLink(title: "Update and versioning implementation decisions (`tarwin/update/package-decision-proposals`) — `package-owned/TarwinUpdatePackageDecisionProposals.swift`.", destination: "doc:tarwin/update/package-decision-proposals")

        DocLink(title: "TRFS specification (`tarwin/trfs/specification-source-contract`) — `package-owned/TrfsSpecificationSourceContract.swift`.", destination: "doc:tarwin/trfs/specification-source-contract")

        DocLink(title: "Android window bridge (`tarwin/tvmm/android-window-bridge`) — `package-owned/TvmmAndroidWindowBridge.swift`.", destination: "doc:tarwin/tvmm/android-window-bridge")

        DocText("Package-owned operator contracts").docHeading(2).tocID("catalogue-package-owned-operator-contracts")

        DocLink(title: "ACPI embedded controller (`tarwin/drivers/acpi-ec/operator-contract`) — `package-owned/TarwinDriversAcpiEcOperatorContract.swift`.", destination: "doc:tarwin/drivers/acpi-ec/operator-contract")

        DocLink(title: "ACPI power devices (`tarwin/drivers/acpi-power/operator-contract`) — `package-owned/TarwinDriversAcpiPowerOperatorContract.swift`.", destination: "doc:tarwin/drivers/acpi-power/operator-contract")

        DocLink(title: "ACPI thermal zones and fans (`tarwin/drivers/acpi-thermal/operator-contract`) — `package-owned/TarwinDriversAcpiThermalOperatorContract.swift`.", destination: "doc:tarwin/drivers/acpi-thermal/operator-contract")

        DocLink(title: "Adreno 740 GPU provider (`tarwin/drivers/adreno-gpu/operator-contract`) — `package-owned/TarwinDriversAdrenoGpuOperatorContract.swift`.", destination: "doc:tarwin/drivers/adreno-gpu/operator-contract")

        DocLink(title: "GPIO (`tarwin/drivers/gpio/operator-contract`) — `package-owned/TarwinDriversGpioOperatorContract.swift`.", destination: "doc:tarwin/drivers/gpio/operator-contract")

        DocLink(title: "HID sensors (`tarwin/drivers/hid-sensors/operator-contract`) — `package-owned/TarwinDriversHidSensorsOperatorContract.swift`.", destination: "doc:tarwin/drivers/hid-sensors/operator-contract")

        DocLink(title: "DesignWareI2C (`tarwin/drivers/i2c-designware/operator-contract`) — `package-owned/TarwinDriversI2cDesignwareOperatorContract.swift`.", destination: "doc:tarwin/drivers/i2c-designware/operator-contract")

        DocLink(title: "I2CHID (`tarwin/drivers/i2c-hid/operator-contract`) — `package-owned/TarwinDriversI2cHidOperatorContract.swift`.", destination: "doc:tarwin/drivers/i2c-hid/operator-contract")

        DocLink(title: "HID input driver (`tarwin/drivers/input/operator-contract`) — `package-owned/TarwinDriversInputOperatorContract.swift`.", destination: "doc:tarwin/drivers/input/operator-contract")

        DocLink(title: "mac-audio (`tarwin/drivers/mac-audio/operator-contract`) — `package-owned/TarwinDriversMacAudioOperatorContract.swift`.", destination: "doc:tarwin/drivers/mac-audio/operator-contract")

        DocLink(title: "macOS MosaicDisplay output (`tarwin/drivers/mac-display/operator-contract`) — `package-owned/TarwinDriversMacDisplayOperatorContract.swift`.", destination: "doc:tarwin/drivers/mac-display/operator-contract")

        DocLink(title: "mac-hid / HostedDeviceWire (`tarwin/drivers/mac-hid/operator-contract`) — `package-owned/TarwinDriversMacHidOperatorContract.swift`.", destination: "doc:tarwin/drivers/mac-hid/operator-contract")

        DocLink(title: "mac-power (`tarwin/drivers/mac-power/operator-contract`) — `package-owned/TarwinDriversMacPowerOperatorContract.swift`.", destination: "doc:tarwin/drivers/mac-power/operator-contract")

        DocLink(title: "Hosted Metal GPU (`tarwin/drivers/metal-gpu/operator-contract`) — `package-owned/TarwinDriversMetalGpuOperatorContract.swift`.", destination: "doc:tarwin/drivers/metal-gpu/operator-contract")

        DocLink(title: "NVMe block driver (`tarwin/drivers/nvme/operator-contract`) — `package-owned/TarwinDriversNvmeOperatorContract.swift`.", destination: "doc:tarwin/drivers/nvme/operator-contract")

        DocLink(title: "Pin control (`tarwin/drivers/pinctrl/operator-contract`) — `package-owned/TarwinDriversPinctrlOperatorContract.swift`.", destination: "doc:tarwin/drivers/pinctrl/operator-contract")

        DocLink(title: "Platform devices (`tarwin/drivers/platform/operator-contract`) — `package-owned/TarwinDriversPlatformOperatorContract.swift`.", destination: "doc:tarwin/drivers/platform/operator-contract")

        DocLink(title: "PS2Input (`tarwin/drivers/ps2/operator-contract`) — `package-owned/TarwinDriversPs2OperatorContract.swift`.", destination: "doc:tarwin/drivers/ps2/operator-contract")

        DocLink(title: "Real-time clock drivers (`tarwin/drivers/rtc/operator-contract`) — `package-owned/TarwinDriversRtcOperatorContract.swift`.", destination: "doc:tarwin/drivers/rtc/operator-contract")

        DocLink(title: "SCMI (`tarwin/drivers/scmi/operator-contract`) — `package-owned/TarwinDriversScmiOperatorContract.swift`.", destination: "doc:tarwin/drivers/scmi/operator-contract")

        DocLink(title: "tvgpu guest driver (`tarwin/drivers/tvgpu/operator-contract`) — `package-owned/TarwinDriversTvgpuOperatorContract.swift`.", destination: "doc:tarwin/drivers/tvgpu/operator-contract")

        DocLink(title: "UFS block driver (`tarwin/drivers/ufs/operator-contract`) — `package-owned/TarwinDriversUfsOperatorContract.swift`.", destination: "doc:tarwin/drivers/ufs/operator-contract")

        DocLink(title: "usb-audio (`tarwin/drivers/usb-audio/operator-contract`) — `package-owned/TarwinDriversUsbAudioOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-audio/operator-contract")

        DocLink(title: "UsbBluetooth (`tarwin/drivers/usb-bluetooth/operator-contract`) — `package-owned/TarwinDriversUsbBluetoothOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-bluetooth/operator-contract")

        DocLink(title: "UsbCcid (`tarwin/drivers/usb-ccid/operator-contract`) — `package-owned/TarwinDriversUsbCcidOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-ccid/operator-contract")

        DocLink(title: "UsbDfu (`tarwin/drivers/usb-dfu/operator-contract`) — `package-owned/TarwinDriversUsbDfuOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-dfu/operator-contract")

        DocLink(title: "UsbNetwork (`tarwin/drivers/usb-net/operator-contract`) — `package-owned/TarwinDriversUsbNetOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-net/operator-contract")

        DocLink(title: "UsbPrinter (`tarwin/drivers/usb-printer/operator-contract`) — `package-owned/TarwinDriversUsbPrinterOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-printer/operator-contract")

        DocLink(title: "UsbSerial (`tarwin/drivers/usb-serial/operator-contract`) — `package-owned/TarwinDriversUsbSerialOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-serial/operator-contract")

        DocLink(title: "USB mass storage (`tarwin/drivers/usb-storage/operator-contract`) — `package-owned/TarwinDriversUsbStorageOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-storage/operator-contract")

        DocLink(title: "USB Type-C (`tarwin/drivers/usb-typec/operator-contract`) — `package-owned/TarwinDriversUsbTypecOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-typec/operator-contract")

        DocLink(title: "usb-video (`tarwin/drivers/usb-video/operator-contract`) — `package-owned/TarwinDriversUsbVideoOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb-video/operator-contract")

        DocLink(title: "USB host: xHCI and the USB core (`tarwin/drivers/usb/operator-contract`) — `package-owned/TarwinDriversUsbOperatorContract.swift`.", destination: "doc:tarwin/drivers/usb/operator-contract")

        DocLink(title: "USB4 and Thunderbolt routers (`tarwin/drivers/usb4/operator-contract`) — `package-owned/TarwinDriversUsb4OperatorContract.swift`.", destination: "doc:tarwin/drivers/usb4/operator-contract")

        DocLink(title: "virtio guest driver (`tarwin/drivers/virtio/operator-contract`) — `package-owned/TarwinDriversVirtioOperatorContract.swift`.", destination: "doc:tarwin/drivers/virtio/operator-contract")

        DocLink(title: "LibTessera on Tarwin (`tarwin/libtessera/operator-contract`) — `package-owned/TarwinLibtesseraOperatorContract.swift`.", destination: "doc:tarwin/libtessera/operator-contract")

        DocLink(title: "Hosted layer zero (`tarwin/arch-hosted/operator-contract`) — `package-owned/TarwinArchHostedOperatorContract.swift`.", destination: "doc:tarwin/arch-hosted/operator-contract")

        DocLink(title: "tarwin-block (`tarwin/block/operator-contract`) — `package-owned/TarwinBlockOperatorContract.swift`.", destination: "doc:tarwin/block/operator-contract")

        DocLink(title: "tarwin-block/kernel-ports — TarwinBlockKernel (`tarwin/block/kernel-ports/operator-contract`) — `package-owned/TarwinBlockKernelPortsOperatorContract.swift`.", destination: "doc:tarwin/block/kernel-ports/operator-contract")

        DocLink(title: "tarwin-block/qos — TarwinBlockQos (`tarwin/block/qos/operator-contract`) — `package-owned/TarwinBlockQosOperatorContract.swift`.", destination: "doc:tarwin/block/qos/operator-contract")

        DocLink(title: "tarwin-block/qos/kernel — TarwinBlockQosKernel (`tarwin/block/qos/kernel/operator-contract`) — `package-owned/TarwinBlockQosKernelOperatorContract.swift`.", destination: "doc:tarwin/block/qos/kernel/operator-contract")

        DocLink(title: "tarwin-block/qos/lifecycle-consumer — TarwinBlockQosLifecycle (`tarwin/block/qos/lifecycle-consumer/operator-contract`) — `package-owned/TarwinBlockQosLifecycleConsumerOperatorContract.swift`.", destination: "doc:tarwin/block/qos/lifecycle-consumer/operator-contract")

        DocLink(title: "Tarwin device mechanisms (26.11.1) (`tarwin/device/operator-contract`) — `package-owned/TarwinDeviceOperatorContract.swift`.", destination: "doc:tarwin/device/operator-contract")

        DocLink(title: "tarwin-device/device-memory (`tarwin/device/device-memory/operator-contract`) — `package-owned/TarwinDeviceDeviceMemoryOperatorContract.swift`.", destination: "doc:tarwin/device/device-memory/operator-contract")

        DocLink(title: "tarwin-device/restart-paths (`tarwin/device/restart-paths/operator-contract`) — `package-owned/TarwinDeviceRestartPathsOperatorContract.swift`.", destination: "doc:tarwin/device/restart-paths/operator-contract")

        DocLink(title: "TarwinDeviceRestart (`tarwin/device/restart/operator-contract`) — `package-owned/TarwinDeviceRestartOperatorContract.swift`.", destination: "doc:tarwin/device/restart/operator-contract")

        DocLink(title: "tarwin-gpu (`tarwin/gpu/operator-contract`) — `package-owned/TarwinGpuOperatorContract.swift`.", destination: "doc:tarwin/gpu/operator-contract")

        DocLink(title: "kmetal-driver (`tarwin/gpu/kmetal-driver/operator-contract`) — `package-owned/TarwinGpuKmetalDriverOperatorContract.swift`.", destination: "doc:tarwin/gpu/kmetal-driver/operator-contract")

        DocLink(title: "tarwin-ipc (`tarwin/ipc/operator-contract`) — `package-owned/TarwinIpcOperatorContract.swift`.", destination: "doc:tarwin/ipc/operator-contract")

        DocLink(title: "tarwin-ipc/ring-memory (`tarwin/ipc/ring-memory/operator-contract`) — `package-owned/TarwinIpcRingMemoryOperatorContract.swift`.", destination: "doc:tarwin/ipc/ring-memory/operator-contract")

        DocLink(title: "Stage-0 QEMU verification (`tarwin/loader/w0/operator-contract`) — `package-owned/TarwinLoaderW0OperatorContract.swift`.", destination: "doc:tarwin/loader/w0/operator-contract")

        DocLink(title: "tarwin-net (`tarwin/net/operator-contract`) — `package-owned/TarwinNetOperatorContract.swift`.", destination: "doc:tarwin/net/operator-contract")

        DocLink(title: "tarwin-power (`tarwin/power/operator-contract`) — `package-owned/TarwinPowerOperatorContract.swift`.", destination: "doc:tarwin/power/operator-contract")

        DocLink(title: "Tarwin random (`tarwin/security/random/operator-contract`) — `package-owned/TarwinSecurityRandomOperatorContract.swift`.", destination: "doc:tarwin/security/random/operator-contract")

        DocLink(title: "Hosted task command protocol, version 3 (`tarwin/task/operator-contract`) — `package-owned/TarwinTaskOperatorContract.swift`.", destination: "doc:tarwin/task/operator-contract")

        DocLink(title: "trfs (`tarwin/trfs/operator-contract`) — `package-owned/TarwinTrfsOperatorContract.swift`.", destination: "doc:tarwin/trfs/operator-contract")

        DocLink(title: "TRFS external-reference tests (`tarwin/trfs/external-reference/operator-contract`) — `package-owned/TarwinTrfsExternalReferenceOperatorContract.swift`.", destination: "doc:tarwin/trfs/external-reference/operator-contract")

        DocLink(title: "TRFS journal (`tarwin/trfs/journal/operator-contract`) — `package-owned/TarwinTrfsJournalOperatorContract.swift`.", destination: "doc:tarwin/trfs/journal/operator-contract")

        DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

        DocText(#"""
        This ledger tracks every markdown source of Tarwin documentation and its DocKit conversion state. States: `converted` means the page or shard exists in this tree with the source's full content; `in progress` means part of the source has a recorded conversion but named sections remain unrepresented; `pending` means the source is not yet converted. At this ledger revision the strict DocKit pipeline does not yet render the complete converted page tree end-to-end: strict extraction rejects the foreign malformed `@DocPage` annotation in `tarwin-task/LifecycleUserExceptionProjectionDoc.swift`, outside this documentation lane's owned shard. Executable `verification` host-tool packages are excluded because they are audit tooling rather than page input. The render precondition for deleting markdown originals therefore remains blocked by that foreign page, not by missing conversion content; markdown deletion remains prohibited until the strict tree renders end-to-end. The validation, boot-validation, release-packaging, package-owned operator, architecture, wire-format and decision-source conversions use the line-preserving audit contract recorded at `tarwin/validation/conversion-integrity`; at this ledger revision that map itself carries all 119 source/page pairs, 21,462 ordered nonheading content lines, 119 exact first-heading page titles and 371 typed lower-level headings, and every pair satisfies the contract. The strict pipeline run behind this revision has not processed 3,636 page units with zero diagnostics; extraction stops at that foreign malformed annotation.
        """#)

        DocText(#"""
        Markdown inventory state counts at this ledger revision: 122 sources, 121 converted, 1 in progress, 0 pending. Of the converted sources, 119 use the line-preserving source-pair contract; the coverage and decision ledgers use their shard-specific conversion-integrity contracts because one source unfolds into many pages.
        """#)

        DocText(#"""
        The validation and operator-guide conversion scope is complete at this revision: `docs/README.md`, `docs/validation.md`, every conformance operator guide including `conformance/e2e/README.md`, `packaging/README.md` and every package-owned validation or operator markdown source named below has a full-fidelity DocKit conversion. The single remaining in-progress markdown source is the central `docs/spec-audit.md` historical audit rather than an operator guide; its unrepresented ranges are recorded explicitly in its ledger entry.
        """#)

        DocText(#"""
        The audit contract is executable through the Swift host tool in `validation/verification`. `verify-tarwin-documentation-index` rechecks every source/page event stream, requires every converted typed heading to carry the deterministic DocKit slug as its stable `.tocID`, rejects additive prose or structural nodes interleaved before a complete converted source stream, requires the `tarwin-operator-conversion-source-end` boundary whenever additive material follows that stream and rechecks the per-source and aggregate counts above, the completeness and state machine of this markdown inventory, the exact title, visible DocKit path, typed navigation destination and source-file provenance named by every individual non-decision, decision-root or decision-gateway catalogue row, malformed page annotations, misplaced decision-shard pages, duplicate DocKit page paths, unannotated swift sources outside the `verification` host-tool packages and the root, gateway and additive decision-shard counts, while never counting host-tool files under `verification` directories carrying a `Package.swift` manifest as documentation pages and rejecting a stray `verification` directory without that package boundary. Its `--benchmark` mode reports the complete audit's elapsed time together with page-unit, markdown-source, strict-pair and carried-line dimensions, giving the validation operation measurable scale evidence without embedding a machine-specific time budget. Its `--emit-integration` mode prints the mechanical catalogue-integration material for the current tree: one ready-to-paste `DocLink` row in exactly the audited spelling for every landed but uncatalogued page, built from the page's own annotation rather than hand-copied, a line naming every stale catalogue row whose page file is absent and the correct documented catalogue and render counts, so integrating another lane's newly landed pages is a paste of verified rows and a count move in the same request rather than manual transcription. The same Swift package builds `convert-tarwin-operator-page`, an explicit one-pair emitter that rewrites an existing strict conversion page from its markdown source with the audited line-preserving transformation and fails closed on unrepresentable structure. The emitter writes an invisible `tarwin-operator-conversion-source-end` boundary after the strict source stream, preserves additive integration material after that boundary on later conversions and refuses unmarked additive content rather than discarding it, so source drift repair is mechanical rather than a manual copy exercise; its `--benchmark` mode records the conversion operation's elapsed time with source-line and emitted-byte dimensions. The package also builds `repair-tarwin-operator-conversions`, the batch driver that re-emits every strict pair whose page is not byte-exact emitter output through the same audited transformation and moves the drifted per-source and aggregate conversion counts in both ledgers, because package-owned markdown sources are edited by the lanes owning those packages and the resulting drift repair is a recurring mechanical cost; a pair the transformation refuses is reported rather than touched, and catalogue or render-count integration remains a separate central-lane operation. A converted source outside the strict source-pair map must be named by a conversion-integrity page owning its shard-specific contract. A documentation lane that lands or renames a page without updating this catalogue, or that edits a markdown source without moving its conversion and counts in the same request, fails that audit rather than relying on later manual reconciliation.
        """#)

        DocText(#"""
        `docs/README.md` — converted into this index page, `tarwin`, in `TarwinDocumentationIndex.swift`. Conversion note: the first heading is the page title, `Status discipline` is a typed DocKit heading, and every remaining nonblank source line is preserved contiguously and in order in DocKit markdown nodes, including the original markdown links and line wrapping. A separate conversion note after the complete source explains how the linked package-owned contracts are represented in this tree; no source statement is intentionally dropped.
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
        `docs/spec-audit.md` — in progress. The foundation and systems shards cover the normative ledger sections §1–§35. The unrepresented source material is the historical fold narrative before `Editing this file`; the editing-rules, status-word and overall-status front matter; ledger sections §36 Implementation plan, §37 Appendix A: layouts and §38 Appendix B: decisions; and the trailing boundary-protocol, specification-correction and open-question appendices. Because those ranges are not fully represented in the shard, the source is not marked converted.
        """#)

        DocText("Unreconciled package-owned markdown inventory").docHeading(2).tocID("unreconciled-package-owned-markdown")

        DocText(#"""
        At this ledger revision the package-owned unreconciled inventory is empty. Every markdown source formerly listed here now has an exact full-fidelity conversion entry above. This does not mark `docs/spec-audit.md` converted: that central audit source remains in progress for the historical fold narrative and trailing appendices named in its own ledger entry. If a new markdown document appears beside a Tarwin package, it belongs in this inventory until the conversion owner proves and records the exact page or pages in the same request.
        """#)
    }
}
