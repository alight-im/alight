import DocKit

/// DocKit conversion of `MM-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-110 — A failed backend object copy reports Unsupported after handle, authority, and extent…", path: "tarwin/decisions/mm/mm-110-a-failed-backend-object-copy-reports-unsupported-after-8f714741")
enum DecisionMM110AFailedBackendObjectCopyReports8F714741 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A failed backend object copy reports Unsupported after handle, authority, and extent validation, rather than OutOfRange.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The composition's copy boundary currently returns only success or failure; a valid range is not out of range merely because its backing provider cannot perform the copy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 829, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
