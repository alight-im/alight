import DocKit

/// Context page for the sharded DocKit conversion of the Tarwin implementation
/// decision ledger.
///
/// Individual decision rows live in additive pages below this folder, sharded by
/// decision identifier prefix. The markdown original remains canonical until the
/// DocKit pipeline renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin implementation decision ledger", path: "tarwin/decisions/ledger")
enum TarwinImplementationDecisionLedger {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tarwin implementation decisions — 26.11.1").docHeading(1).tocID("source-title")

        DocText(#"""
        TW-001 through TW-023 in [Appendix B](../../tessera/roadmap/Tarwin.md) remain normative. These choices resolve implementation details; none is a conformance waiver.
        """#)

        DocText("Conversion shape").docHeading(1).tocID("conversion-shape")

        DocText(#"""
        Each row of the markdown ledger is converted to its own DocKit page beneath this folder. Pages are sharded by decision identifier prefix and named with a short content digest, so later ledger additions are new files rather than edits to a shared monolithic page. Rows whose identifiers repeat in the markdown remain distinct pages in source order. Structurally irregular source rows are preserved with explicit provenance rather than repaired by inventing missing text.
        """#)

        DocText(#"""
        The headed markdown columns are Id, Decision and Reason. Some source rows carry additional unheaded columns, including specification references, evidence references, rejected alternatives or ledger status; those cells are preserved as separate content on the affected decision pages. Test and evidence references embedded in reason cells remain verbatim in those cells.
        """#)

        DocText(#"""
        Markdown table delimiters are not decision text. A pipe escaped for the markdown table with a preceding backslash is therefore decoded to the literal vertical bar the table renderer would show, while bitwise-or and concatenation operators written with vertical bars remain inside the decision or reason cell that owns them.
        """#)

        DocText("LibTessera on Tarwin (§31, `libtessera/`)").docHeading(1).tocID("libtessera-section")

        DocText(#"""
        Rows after this heading in the markdown ledger belong to the LibTessera on Tarwin section. Each affected page carries that ledger-section provenance.
        """#)
    }
}
