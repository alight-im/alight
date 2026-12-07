import DocKit

/// DocKit conversion of `MM-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-090 — The pagerless commit path refuses compressed or swapped pages before allocating any…", path: "tarwin/decisions/mm/mm-090-the-pagerless-commit-path-refuses-compressed-or-swapped-cb37fefc")
enum DecisionMM090ThePagerlessCommitPathRefusesCompressedCB37FEFC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The pagerless commit path refuses compressed or swapped pages before allocating any holes in the same object range. It does not report successful commitment until those pages have actually been restored to physical frames.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 promises physical backing on successful commit. A compressed block or swap slot is not a resident frame; transparent commit of those representations still requires the owning pool and swap provider to be wired into the call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 810, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
