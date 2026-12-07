import DocKit

/// DocKit conversion of `OB-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-038 — Every kernel emit site writes through KernelTraceRings.emit, naming only its CPU, its class and its event.", path: "tarwin/decisions/ob/ob-038-every-kernel-emit-site-writes-through-kerneltracerings-8bf520ca")
enum DecisionOB038EveryKernelEmitSiteWritesThrough8BF520CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every kernel emit site writes through `KernelTraceRings.emit`, naming only its CPU, its class and its event. A ring admits one writer at a time through an atomic flag: an emission that arrives while the same ring is being written (an interrupt taken inside an emission, or another CPU reporting on this CPU's run queue) is not recorded and is counted in the ring's lost-event word, as is an event that finds the ring full. A site that supplies its own Monotonic reading older than the ring's newest record is recorded at the newest record's instant.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 gives each CPU a ring but kernel paths do not all run with interrupts off on the CPU they report for, and section 28.2 forbids neither. Waiting for the ring would be a lock on the interrupt path and writing concurrently would corrupt a record, so the event is dropped and counted. The Perfetto drain (and any reader) requires non-decreasing time per ring; a reading taken just before an interrupt's record must not stop the drain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 428, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
