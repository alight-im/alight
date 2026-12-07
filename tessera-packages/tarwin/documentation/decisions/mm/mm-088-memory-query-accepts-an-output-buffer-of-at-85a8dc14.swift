import DocKit

/// DocKit conversion of `MM-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-088 — Memory.query accepts an output buffer of at least 56 bytes, writes only the 56-byte…", path: "tarwin/decisions/mm/mm-088-memory-query-accepts-an-output-buffer-of-at-85a8dc14")
enum DecisionMM088MemoryQueryAcceptsAnOutputBuffer85A8DC14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.query` accepts an output buffer of at least 56 bytes, writes only the 56-byte MappingInfo and returns BufferTooSmall with detail 56 when the buffer is shorter. An overflowing output span is rejected before user copying.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The result layout is 56 bytes and §4 defines BufferTooSmall detail as the required size. A larger capacity is not a different result layout and must not be rejected or overwritten beyond the result.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 808, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
