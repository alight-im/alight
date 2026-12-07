import DocKit

/// DocKit conversion of `OB-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-008 — Each kernel trace ring has one composition-bound KernelTraceProducer for exactly one physical CPU.", path: "tarwin/decisions/ob/ob-008-each-kernel-trace-ring-has-one-composition-bound-eb6ac4ef")
enum DecisionOB008EachKernelTraceRingHasOneEB6AC4EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each kernel trace ring has one composition-bound `KernelTraceProducer` for exactly one physical CPU. The producer rejects writes made on another CPU, user-record kinds, and regressing Monotonic timestamps before reserving a slot; equal timestamps are valid. A full ring never overwrites an unconsumed record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 requires per-CPU kernel rings and per-thread user rings but does not state the ownership boundary. Binding the producer CPU preserves the single-writer ring protocol under interrupts and migration, while rejecting wrong-ring and non-Monotonic input before reservation keeps malformed evidence from displacing valid trace records.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 398, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
