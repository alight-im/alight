import DocKit

/// DocKit conversion of `AC-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-033 — The guest's Trace cases (trace.log-filter-ring, trace.counters-ownership…", path: "tarwin/decisions/ac/ac-033-the-guest-s-trace-cases-trace-log-filter-c3772144")
enum DecisionAC033TheGuestSTraceCasesTraceC3772144 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's Trace cases (`trace.log-filter-ring`, `trace.counters-ownership`, `trace.per-cpu-events`, `trace.user-ring`, `trace.monotonic`, `trace.counter-callchains`) run `TarwinTrace` itself on the three machines: the rings are written by every processor QEMU gives the guest and read back through the mapped ring region with the service-side views and parsers, between guard pages the kernel is never told about. `trace.monotonic` stamps events from the machine's clock; the other cases use a counter that only orders readings, because they are not about the clock. The counter unit a `PerformanceSession` programs and the stopped thread's stack a sample walks are memory the case builds, not a PMU and not a live thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28 fixes what is recorded, refused and counted, which `TarwinTrace` implements without a running trace or logger service; the guest has no user threads and QEMU's TCG machines expose no dependable PMU, so the cases prove the session and sampling rules on the target instruction sets and leave hardware counter programming to the architecture packages' own evidence. Ring geometry, record sizes, the sampling interval and the chain bound are read from the kernel's declarations, so the cases do not restate them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2237, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
