import DocKit

/// DocKit conversion of `OB-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-114 — PerfettoKernelEvidence is the trace service's one noncopyable export composition of the…", path: "tarwin/decisions/ob/ob-114-perfettokernelevidence-is-the-trace-service-s-one-63ead71b")
enum DecisionOB114PerfettokernelevidenceIsTheTraceServiceS63EAD71B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PerfettoKernelEvidence` is the trace service's one noncopyable export composition of the kernel evidence a boot image publishes: the single kernel log ring plus every per-CPU kernel trace ring, all track declarations allocated from one counter. Construction refuses an empty CPU set and duplicate CPU identities; track names use the rings' self-describing CPU numbers, not the caller's array positions. One step exports at most one record, taking sources in round-robin order with the log first initially and the cursor advancing only after accepted progress. Empty rings are skipped inside a step; output backpressure or invalid evidence ends it at that source without moving the cursor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-109 composed one ring correctly, but a service still had to fan in the boot log and every CPU by hand. A hand-rolled loop can starve the log behind a busy CPU, split track allocation so two tracks collide, or continue past one CPU's malformed evidence and present the rest as a complete boot record. The round-robin cursor is the smallest fair rule that needs no timestamps to be compared across independently produced rings; Perfetto packets carry their own Monotonic times, so cross-ring ordering need not be invented. Stopping on backpressure or invalid evidence preserves OB-109's exact consumption contract rather than letting later rings hide the fact that output or evidence was not accepted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 209, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
