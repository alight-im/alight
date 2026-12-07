import DocKit

/// DocKit conversion of `OB-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-021 — Performance-sample records are variable-length canonical bytes: version, backend, zero…", path: "tarwin/decisions/ob/ob-021-performance-sample-records-are-variable-length-canonical-73315727")
enum DecisionOB021PerformanceSampleRecordsAreVariableLength73315727 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Performance-sample records are variable-length canonical bytes: version, backend, zero reserved bytes, frame and shadow counts, Monotonic time and target in a fixed header, followed by tightly packed nonzero frame PCs and shadow-stack PCs with no trailing bytes. The consumer validates the exact length and every scalar before decoding any PC.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 requires sampling records but does not define their handoff representation. Counted tight packing avoids publishing fixed-capacity padding that could retain prior kernel PCs, while exact validation gives the trace service the same malformed-shared-memory boundary as the kernel and user trace rings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 411, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
