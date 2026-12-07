import DocKit

/// DocKit conversion of `MM-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-097 — A reclaim step tries eligible compression and swap candidates in coldness order until…", path: "tarwin/decisions/mm/mm-097-a-reclaim-step-tries-eligible-compression-and-swap-96cba1f1")
enum DecisionMM097AReclaimStepTriesEligibleCompression96CBA1F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A reclaim step tries eligible compression and swap candidates in coldness order until one succeeds or all have failed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An incompressible page or a swap destination too small for one block does not prove that other pages cannot be reclaimed, so stopping after the first failure could escalate to jetsam prematurely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 817, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
