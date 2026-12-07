import DocKit

/// DocKit conversion of `MM-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-098 — Committing any page of a discarded contiguous object, including through a shared…", path: "tarwin/decisions/mm/mm-098-committing-any-page-of-a-discarded-contiguous-object-f78d5d68")
enum DecisionMM098CommittingAnyPageOfADiscardedF78D5D68 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Committing any page of a discarded contiguous object, including through a shared window, rematerializes the whole object as one reserve run. Commit preflights that run and fails without allocating ordinary pages when none is available.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Contiguous objects retain their physical-layout guarantee after volatile discard; filling only the requested hole from ordinary backing would break that guarantee while reporting successful commitment.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 818, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
