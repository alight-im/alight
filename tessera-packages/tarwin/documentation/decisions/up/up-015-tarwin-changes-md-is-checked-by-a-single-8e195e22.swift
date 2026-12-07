import DocKit

/// DocKit conversion of `UP-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-015 — TARWIN-CHANGES.md is checked by a single-pass validator: every ## YY.M.W entry must…", path: "tarwin/decisions/up/up-015-tarwin-changes-md-is-checked-by-a-single-8e195e22")
enum DecisionUP015TarwinChangesMdIsCheckedBy8E195E22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TARWIN-CHANGES.md` is checked by a single-pass validator: every `## YY.M.W` entry must contain all nine headings at the start of a line (Markdown emphasis allowed), entries run strictly newest-first or oldest-first, and the train being built must have an entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.6 states the required contents; a strict order makes duplicate detection constant-state however many trains the log holds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2101, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
