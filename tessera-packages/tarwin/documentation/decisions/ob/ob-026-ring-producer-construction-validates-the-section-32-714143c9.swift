import DocKit

/// DocKit conversion of `OB-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-026 — Ring producer construction validates the section 32 geometry before a producer object…", path: "tarwin/decisions/ob/ob-026-ring-producer-construction-validates-the-section-32-714143c9")
enum DecisionOB026RingProducerConstructionValidatesTheSection714143C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring producer construction validates the section 32 geometry before a producer object exists: 64 through 65,536 entries and a power of two. This applies uniformly to the generic trace producer, per-CPU kernel trace producer, per-thread user trace producer and kernel log producer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 32 makes that geometry a kernel-wide ring limit, not a per-call advisory. Before construction-time validation an invalid producer object could exist but fail every reserve, turning a composition error into silent event loss and inflated drop counts. Failing construction makes the invalid ring impossible while keeping the hit path free of repeated geometry checks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 416, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
