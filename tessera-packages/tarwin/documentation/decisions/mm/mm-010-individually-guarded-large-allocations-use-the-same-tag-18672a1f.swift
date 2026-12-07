import DocKit

/// DocKit conversion of `MM-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-010 — Individually guarded large allocations use the same tag/quarantine split as small…", path: "tarwin/decisions/mm/mm-010-individually-guarded-large-allocations-use-the-same-tag-18672a1f")
enum DecisionMM010IndividuallyGuardedLargeAllocationsUseThe18672A1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Individually guarded large allocations use the same tag/quarantine split as small zones: MTE slots are retagged and may be reused immediately, while non-MTE slots join a caller-completed batch quarantine before same-type reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.3 applies initialization and tagging to all kernel allocations; section 14.4 does not exempt large objects. Reuse remains same-type only, so batching does not weaken type isolation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 601, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
