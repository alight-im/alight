import DocKit

/// DocKit conversion of `VM-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-001 — Negotiate only implemented features on split queues.", path: "tarwin/decisions/vm/vm-001-negotiate-only-implemented-features-on-split-queues-b524cbad")
enum DecisionVM001NegotiateOnlyImplementedFeaturesOnSplitB524CBAD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Negotiate only implemented features on split queues. Snapshot descriptor metadata, pin guest-object spans, bound private I/O buffers and publish used entries after completion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Unsupported packed/indirect descriptors cannot be interpreted as host addresses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 322, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
