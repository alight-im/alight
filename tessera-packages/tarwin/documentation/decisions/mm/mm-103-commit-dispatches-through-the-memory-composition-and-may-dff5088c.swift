import DocKit

/// DocKit conversion of `MM-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-103 — Commit dispatches through the memory composition and may restore compressed, swapped…", path: "tarwin/decisions/mm/mm-103-commit-dispatches-through-the-memory-composition-and-may-dff5088c")
enum DecisionMM103CommitDispatchesThroughTheMemoryCompositionDFF5088C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Commit dispatches through the memory composition and may restore compressed, swapped and file pages using its backing providers before guaranteeing residency. A context without those providers retains the pagerless fail-closed behavior.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Commit must preserve existing contents and provide physical backing immediately; restoring through the owning providers avoids falsely reporting exhaustion for recoverable pages without fabricating data when a provider is absent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 823, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
