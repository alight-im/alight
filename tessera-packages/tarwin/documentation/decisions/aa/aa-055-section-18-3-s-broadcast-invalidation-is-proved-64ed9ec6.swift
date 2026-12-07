import DocKit

/// DocKit conversion of `AA-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-055 — Section 18.3's broadcast invalidation is proved across CPUs by…", path: "tarwin/decisions/aa/aa-055-section-18-3-s-broadcast-invalidation-is-proved-64ed9ec6")
enum DecisionAA055Section183SBroadcastInvalidation64ED9EC6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 18.3's broadcast invalidation is proved across CPUs by `tarwin-arch-aarch64/tests/ShootdownProbe/run.sh` on two QEMU CPUs (multi-threaded TCG, PSCI start through `tarwin_aarch64_secondary_entry`). Both CPUs enter one user root through `switchArmUserRoot` with one `ContextIDGenerations` allocator (AA-050), so they hold the same ASID; CPU 0 edits leaves and CPU 1 reports, through a mailbox, what each address reads or which fault it takes. The control is an edit followed only by the local form `tlbi vale1`: CPU 0 reads the new frame and CPU 1 must still read the old one, or the probe fails, since without that staleness a passing broadcast would prove nothing. The broadcasts under test are `ArmLiveEditSequence` (frame change by break-before-make, permission downgrade, unmap) and `ArmTlbiInvalidationPlan` executed by `armInvalidateStage1Plan` alone, single-page and, where ID_AA64ISAR0_EL1.TLB reports FEAT_TLBIRANGE, the one-instruction range form for two pages. Before each staleness check CPU 1 reads the pages again, because an invalidation may drop more translations than it names. No wrong-ASID control is made: QEMU's page flush does not match on ASID, so it would pass for the wrong reason.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2380, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
