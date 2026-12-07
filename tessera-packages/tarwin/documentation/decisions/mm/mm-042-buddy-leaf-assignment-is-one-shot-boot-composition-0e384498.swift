import DocKit

/// DocKit conversion of `MM-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-042 — Buddy-leaf assignment is one-shot boot composition: an unassigned leaf backs neither…", path: "tarwin/decisions/mm/mm-042-buddy-leaf-assignment-is-one-shot-boot-composition-0e384498")
enum DecisionMM042BuddyLeafAssignmentIsOneShot0E384498 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Buddy-leaf assignment is one-shot boot composition: an unassigned leaf backs neither ordinary nor contiguous allocation, and its CPU ownership plus ordinary/reserve use can never be reclassified after assignment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires per-CPU page lists and contiguous allocations from boot-reserved regions. Mutable classification lets already distributed ordinary pages become a DMA reserve, or reserve pages enter the ordinary supply; fail-closed one-shot assignment is the fixed-at-boot reading.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 633, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
