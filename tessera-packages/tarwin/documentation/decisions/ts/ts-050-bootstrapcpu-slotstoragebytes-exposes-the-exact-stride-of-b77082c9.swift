import DocKit

/// DocKit conversion of `TS-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-050 — BootstrapCPU.slotStorageBytes exposes the exact stride of one fixed scheduler thread…", path: "tarwin/decisions/ts/ts-050-bootstrapcpu-slotstoragebytes-exposes-the-exact-stride-of-b77082c9")
enum DecisionTS050BootstrapcpuSlotstoragebytesExposesTheExactStrideB77082C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BootstrapCPU.slotStorageBytes` exposes the exact stride of one fixed scheduler thread slot for footprint accounting. Occupancy lasts from scheduler create until remove regardless of sleep, suspension, migration or realtime revocation; free capacity in the fixed 64-slot queue remains kernel slack, and the slot type stays private to the scheduler lane.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        HK-021 deferred scheduler-slot charging to this lane and HK-022 fixes executing-process ownership; section 13.13 counts kernel memory in footprint but does not define the cross-module seam. A read-only stride preserves scheduler ownership of queue semantics while memory accounting charges exact occupied storage instead of inventing a size.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 876, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
