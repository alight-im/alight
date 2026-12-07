import DocKit

/// DocKit conversion of `PO-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PO-001 — Register wake sources only against resolved owner process and device identities.", path: "tarwin/decisions/po/po-001-register-wake-sources-only-against-resolved-owner-process-d1b6071b")
enum DecisionPO001RegisterWakeSourcesOnlyAgainstResolvedD1B6071B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Register wake sources only against resolved owner process and device identities. Disabled, unregistered, patternless or nonmatching events cannot wake or be attributed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26 requires attribution; a caller-chosen label or loosely matched packet would falsify power diagnostics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 331, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
