import DocKit

/// DocKit conversion of `AA-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-042 — A live aarch64 stage-one entry is replaced by the sequence armStageOneLiveEdit selects.", path: "tarwin/decisions/aa/aa-042-a-live-aarch64-stage-one-entry-is-replaced-9add061b")
enum DecisionAA042ALiveAarch64StageOneEntry9ADD061B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A live aarch64 stage-one entry is replaced by the sequence `armStageOneLiveEdit` selects. Over an invalid entry: store. To an invalid entry: store, then invalidate. Leaf to leaf with the same output address, contiguous hint, nG, shareability, NS and memory attribute index: store, then invalidate. Everything else (another frame, memory type or scope, block split, table collapse, table repoint): store the invalid descriptor, invalidate and wait, then store the new value. FEAT_BBM is not used and an unset access flag is not treated as uncached. When the old entry is a table the invalidation is the all-levels form over the entry's whole span. If that span needs more than 512 invalidation instructions the edit flushes the ASID instead, or all of stage one for a global entry. `ArmLiveEditSequence` yields the steps in order; stores go through the gated writer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13 and 25.2.1 require live page-table edits but leave the aarch64 ordering to the architecture, which makes conflicting cached translations of one address unpredictable. Using break-before-make for every change not provably outside the architecture's list is the safe default; permission-only changes stay in place because break-before-make there would open a window of spurious faults on every protection change. Ignoring FEAT_BBM and the access-flag shortcut removes two per-CPU feature dependencies from correctness. A broadcast invalidation is served by every CPU, so past a few hundred one flush costs less; 512 matches the count at which a 32 MiB span without range instructions would otherwise issue 2,048.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1509, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
