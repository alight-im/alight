import DocKit

/// DocKit conversion of `EX-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-009 — Byte-granular user buffers need no alignment, and a zero-length buffer performs no…", path: "tarwin/decisions/ex/ex-009-byte-granular-user-buffers-need-no-alignment-and-a3001d6d")
enum DecisionEX009ByteGranularUserBuffersNeedNoA3001D6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Byte-granular user buffers need no alignment, and a zero-length buffer performs no access even at address zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 specifies fault-recoverable user copies but not buffer validation details. Since no byte is accessed for length zero, rejecting its address would add an unspecified failure; nonzero ranges still fail closed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 589, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
