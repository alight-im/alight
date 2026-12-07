import DocKit

/// DocKit conversion of `MM-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-047 — Job memory charges use overflow-checked exact arithmetic: a charge that would overflow…", path: "tarwin/decisions/mm/mm-047-job-memory-charges-use-overflow-checked-exact-arithmetic-eb6f97b3")
enum DecisionMM047JobMemoryChargesUseOverflowCheckedEB6F97B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job memory charges use overflow-checked exact arithmetic: a charge that would overflow fails instead of saturating. Saturation remains correct only for read-only footprint reporting, never for accounting that must later be uncharged exactly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.5 requires kernel memory charged to the job. A saturated ledger cannot be uncharged exactly — freeing in charge order leaves residue and freeing out of order underflows the true total, so saturation silently corrupts every later accounting decision.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 638, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
