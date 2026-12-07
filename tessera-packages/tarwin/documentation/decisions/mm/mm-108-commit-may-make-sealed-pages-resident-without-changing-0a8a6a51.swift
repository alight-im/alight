import DocKit

/// DocKit conversion of `MM-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-108 — Commit may make sealed pages resident without changing their contents, including…", path: "tarwin/decisions/mm/mm-108-commit-may-make-sealed-pages-resident-without-changing-0a8a6a51")
enum DecisionMM108CommitMayMakeSealedPagesResident0A8A6A51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Commit may make sealed pages resident without changing their contents, including through sealed shared windows; decommit and writes remain prohibited. This supersedes the commit restrictions in MM-085 and MM-089.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A seal forbids writes, while commit guarantees residency and preserves existing bytes. Read faults already restore sealed backing without granting write access.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 827, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
