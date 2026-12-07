import DocKit

/// DocKit conversion of `MM-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-111 — A failed backend decommit reports Unsupported after argument, mapping, and authority…", path: "tarwin/decisions/mm/mm-111-a-failed-backend-decommit-reports-unsupported-after-bd116685")
enum DecisionMM111AFailedBackendDecommitReportsUnsupportedBD116685 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A failed backend decommit reports Unsupported after argument, mapping, and authority validation, rather than InvalidArgument.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The composition's decommit boundary returns only success or failure; missing backing providers and other backend refusals do not make a valid address range malformed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 830, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
