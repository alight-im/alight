import DocKit

/// DocKit conversion of `MM-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-099 — Pagerless commit succeeds for already-resident file leases and private file copies, but…", path: "tarwin/decisions/mm/mm-099-pagerless-commit-succeeds-for-already-resident-file-leases-1438840d")
enum DecisionMM099PagerlessCommitSucceedsForAlreadyResident1438840D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Pagerless commit succeeds for already-resident file leases and private file copies, but fails if any requested file page needs restoration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A live pager lease or private frame already provides physical backing; rejecting it as out of memory is incorrect, while manufacturing anonymous backing for a file hole would lose file contents.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 819, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
