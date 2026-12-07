import DocKit

/// DocKit conversion of `OB-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-117 — PerfettoTraceEvidence is the trace service's one live fan-in of kernel and user…", path: "tarwin/decisions/ob/ob-117-perfettotraceevidence-is-the-trace-service-s-one-live-4d39239c")
enum DecisionOB117PerfettotraceevidenceIsTheTraceServiceS4D39239C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PerfettoTraceEvidence` is the trace service's one live fan-in of kernel and user evidence: OB-114's kernel composition is the first fair source, every attached per-thread user ring is a peer source, and one long-lived `PerfettoTrackAllocator` allocates every kernel, thread and counter track of the output stream. User rings occupy caller-bounded slots and are attached or detached only through generation-checked tokens; the same mapping cannot be attached twice, a stale token cannot detach a slot's later occupant, attachment resumes at the ring's published tail, and a detached ring's track UUID is never reused in the same stream. Attachment, detachment and cursor movement use a free list, a mapping index and a doubly linked active list rather than scans of empty slots. Output backpressure or invalid evidence leaves the fair cursor at the exact source that failed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-114 and OB-115 each proved one half of the service boundary, but composing them by hand required two allocators or another fan-in loop. Two allocators can give a user counter the UUID of a kernel CPU track, and a hand-written loop can starve one side, replay a replaced ring, or keep scanning a fixed process table as most slots stay empty. One composition is needed because these properties are not independent conveniences: the output stream is self-describing only when every track comes from one namespace, and backpressure exactness is meaningful only when the fair cursor names the same source on retry. The behavior tests prove cross-namespace allocation, kernel/user fairness, generation-checked detachment, replacement-tail resumption, invalid-evidence fail-closed ordering and counter-declaration retries; the scale benchmark measures export steps after 20,000 records with 4,096 reserved user slots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 185, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
