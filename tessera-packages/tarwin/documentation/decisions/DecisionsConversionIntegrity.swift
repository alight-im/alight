import DocKit

/// Conversion-integrity evidence for the DocKit conversion of the Tarwin and
/// Tessera implementation decision ledgers.
///
/// This page records what the conversion covers, the fidelity rules it follows,
/// the irregular source rows it preserves explicitly and the verification that
/// was run over the converted tree. It is additive evidence for the retirement
/// review of the markdown sources; it does not replace them while the DocKit
/// pipeline is still being brought up end-to-end.
@DocPage(title: "Decision ledger conversion integrity", path: "tarwin/decisions/conversion-integrity")
enum DecisionsConversionIntegrity {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Scope").docHeading(1).tocID("scope")

        DocText(#"""
        Two markdown decision sources are converted into DocKit pages beneath `tarwin/decisions`. The Tarwin implementation decision ledger `tessera-packages/tarwin/docs/decisions.md` carries 3,090 table rows in two sections: 2,138 rows in the main `Tarwin implementation decisions — 26.11.1` section and 952 rows in the `LibTessera on Tarwin (§31, libtessera/)` section. The cross-cutting Tessera implementation decision log `docs/decisions.md` carries 9 rows, TJ-001 through TJ-009.
        """#)

        DocText(#"""
        The converted tree holds 3,100 decision pages plus the two context pages `TarwinImplementationDecisionLedger` and `TesseraImplementationDecisionLog`. The page count exceeds the row count by one because one physical markdown line carries two decision rows, as catalogued under irregular source rows below. Pages are sharded into 49 directories named by the lowercased decision-identifier prefix, one file per page, so a later ledger addition is a new file in an existing or new shard rather than an edit to a shared page.
        """#)

        DocText("Fidelity rules").docHeading(1).tocID("fidelity-rules")

        DocText(#"""
        Decision and reason cells are preserved verbatim. No row is compressed into a summary, no missing text is invented and no corrupt text is repaired by guessing. Test references and evidence references embedded in reason cells remain verbatim inside those cells. References carried in additional unheaded markdown columns are preserved as separately headed content on the affected pages rather than being compressed away.
        """#)

        DocText(#"""
        Markdown table delimiters are not decision text. A pipe escaped for the markdown table with a preceding backslash is decoded to the literal vertical bar the table renderer would show, while bitwise-or and concatenation operators written with vertical bars remain inside the decision or reason cell that owns them. No converted page retains a backslash-escaped pipe.
        """#)

        DocText(#"""
        Rows whose markdown has only one populated cell after the identifier are converted with a single combined decision-and-rationale section: the conversion does not invent a boundary the source does not draw. 71 rows convert this way. Rows whose identifiers repeat in the markdown remain distinct pages in source order; the repeated identifiers are SY-001 (ledger lines 596 and 652) and AR-045 (ledger lines 1732 and 1734), and each affected page records its occurrence ordinal in its provenance.
        """#)

        DocText("Irregular source rows").docHeading(1).tocID("irregular-source-rows")

        DocText(#"""
        The markdown ledger contains corruption the conversion preserves explicitly rather than silently repairing. Ledger line 2896 truncates the OB-091 reason cell mid-word at `zero initialization prevent` and then continues with an embedded PD-133 row whose row marker begins inside the same physical line. The conversion keeps both decisions as distinct pages: the OB-091 page records the mid-word ending and the absence of a closing table pipe, and the PD-133 page records that its row begins inside the preceding physical line. No missing text was invented for either row.
        """#)

        DocText(#"""
        Ledger line 2897 is an unheaded fragment beginning `t, because a hit's bound of 1,000,000 instructions` that exactly duplicates a suffix of the OB-093 row rather than forming a distinct decision. The fragment is retained verbatim on the OB-093 page under a stray-duplicate-suffix heading so the conversion drops no source text, with an explanation of what the fragment is.
        """#)

        DocText("Verification").docHeading(1).tocID("verification")

        DocText(#"""
        The converted tree was verified against the markdown sources in both directions. In the forward direction, every content section of every decision page appears verbatim in the markdown row its provenance names, after normalising whitespace and decoding table escapes: 3,099 of 3,100 pages match exactly, and the single exception is the OB-093 stray-suffix section whose explanatory prose is conversion metadata while its quoted fragment was verified against ledger line 2897 separately. In the reverse direction, every character of every markdown table row is covered by the union of the pages converted from that row, so no decision, reason, evidence reference or test reference was dropped.
        """#)

        DocText(#"""
        Structural verification found no duplicate Swift enum names, no duplicate `@DocPage` paths and no duplicate page titles across the 3,102 files, and every page sits in the shard directory named by its decision-identifier prefix. Every file parses cleanly as Swift under `swiftc -parse`. The audit was run with the workspace at main sequence 20002, where the converted tree is landed; the markdown sources at that sequence are byte-identical to the converted inputs.
        """#)
    }
}
