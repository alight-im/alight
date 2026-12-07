import DocKit

/// DocKit conversion of `OB-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-016 — The kernel-log ring has a service-owned KernelLogDrain cursor.", path: "tarwin/decisions/ob/ob-016-the-kernel-log-ring-has-a-service-owned-ec68e935")
enum DecisionOB016TheKernelLogRingHasAEC68E935 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel-log ring has a service-owned `KernelLogDrain` cursor. It validates the complete canonical slot after acquiring the producer head, treats output backpressure as no-progress, and releases the shared consumer tail only after the logger accepts the entry; impossible heads or malformed bytes never advance the tail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.1 requires kernel entries to reach the logger service through a ring but does not define consumer failure ordering. Advancing before validation or delivery would silently discard evidence and let a torn or corrupted slot disappear; leaving the tail unchanged preserves backpressure and makes corruption visible instead of converting it into loss.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 406, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
