import DocKit

/// DocKit conversion of `MM-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-100 — Decommitting a private file page records an anonymous zero hole, including for shared…", path: "tarwin/decisions/mm/mm-100-decommitting-a-private-file-page-records-an-anonymous-b94b129c")
enum DecisionMM100DecommittingAPrivateFilePageRecordsB94B129C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Decommitting a private file page records an anonymous zero hole, including for shared windows and compressed or swapped copies. Pagerless decommit of a shared file page fails instead of merely releasing its lease.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Decommit promises zero contents afterward; an ordinary file hole would reload the original bytes, while dropping a shared cache lease alone leaves the file unchanged. A shared-file implementation still needs a pager-backed zero-and-release operation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 820, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
