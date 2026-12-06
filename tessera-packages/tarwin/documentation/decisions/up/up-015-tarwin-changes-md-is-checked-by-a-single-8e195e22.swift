import DocKit

/// DocKit conversion of `UP-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "UP-015 — TARWIN-CHANGES.md is checked by a single-pass validator: every ## YY.M.W entry must…", path: "tarwin/decisions/up/up-015-tarwin-changes-md-is-checked-by-a-single-8e195e22")
enum DecisionUP015TarwinChangesMdIsCheckedBy8E195E22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        `TARWIN-CHANGES.md` is checked by a single-pass validator: every `## YY.M.W` entry must contain all nine headings at the start of a line (Markdown emphasis allowed), entries run strictly newest-first or oldest-first, and the train being built must have an entry.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §33.6 states the required contents; a strict order makes duplicate detection constant-state however many trains the log holds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2101, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
