import DocKit

/// DocKit conversion of `EX-176` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-176 — The six Trace calls (TarwinCall.traceEnabled, traceBegin, traceEnd, traceInstant…", path: "tarwin/decisions/ex/ex-176-the-six-trace-calls-tarwincall-traceenabled-tracebegin-7623446f")
enum DecisionEX176TheSixTraceCallsTarwincallTraceenabled7623446F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The six `Trace` calls (`TarwinCall.traceEnabled`, `traceBegin`, `traceEnd`, `traceInstant`, `traceCounter`, `traceFlow`) run over the same context (`TraceCallContext`). They serve a thread that has no ring of its own (LT-037). An event is written, on the CPU the call runs on, to that CPU's ring in the region the trace service maps (`KernelDiagnosticsSpace.traceRegion`, layout in `UserTraceRingLayout`): 64 to 65,536 slots of 272 bytes, each the koid of the calling process and thread followed by the 256-byte user trace record of section 28.2, byte for byte what a thread's own ring holds (the tests read every kind back through tarwin-trace's `parseUserTraceRecord`). Unconsumed events are never overwritten: with the ring full, or with a tail the service cannot have reached, the event is counted in the ring's `lost` word. An event a record cannot hold (arguments beyond the room left after category and name, or no name where the record needs one) is counted as lost too, never truncated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A per-thread ring names its thread by being its ring; a shared ring has to carry the attribution in the slot. The provider has no error path for an enabled event, so what cannot be recorded is counted where the service sees it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 966, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
