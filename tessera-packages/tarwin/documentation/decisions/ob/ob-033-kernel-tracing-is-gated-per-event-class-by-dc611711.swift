import DocKit

/// DocKit conversion of `OB-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-033 — Kernel tracing is gated per event class by KernelTraceGate, one atomic word with a bit per class.", path: "tarwin/decisions/ob/ob-033-kernel-tracing-is-gated-per-event-class-by-dc611711")
enum DecisionOB033KernelTracingIsGatedPerEventDC611711 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel tracing is gated per event class by `KernelTraceGate`, one atomic word with a bit per class. An emit site tests its bit before reading the clock, building the event or touching the ring. Classes start off; the trace service turns them on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 does not say how tracing is turned on, but an always-on context-switch and system-call trace would tax every path it names. The gate gives trace sites the same one-compare disabled cost section 28.1 requires of log entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 423, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
