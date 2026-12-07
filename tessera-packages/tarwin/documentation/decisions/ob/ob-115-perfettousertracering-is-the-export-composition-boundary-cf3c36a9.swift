import DocKit

/// DocKit conversion of `OB-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-115 — PerfettoUserTraceRing is the export composition boundary of one canonical per-thread…", path: "tarwin/decisions/ob/ob-115-perfettousertracering-is-the-export-composition-boundary-cf3c36a9")
enum DecisionOB115PerfettousertraceringIsTheExportCompositionBoundaryCF3C36A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PerfettoUserTraceRing` is the export composition boundary of one canonical per-thread user trace ring: it binds OB-100's consuming end to one service-allocated Perfetto track, emits the thread declaration exactly before the track's first accepted event, and propagates output backpressure into the ring sink so the shared tail moves only after the complete event packet is accepted. The track label is the service's association state, never a byte of the ring. `step` borrows the service's one track allocator because counters intern service-wide: a repeated `(category, name)` is one dictionary lookup with no second descriptor, a newly interned counter's descriptor precedes its first event, and a counter the allocator cannot intern is invalid evidence, as are category or name bytes that are not valid UTF-8 and a timestamp going backwards on the thread's track. A replacement export value resumes at the ring's published tail, so taken records are never replayed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-109 and OB-114 composed the kernel's rings, but a user ring still had to be wired to the exporter by hand: the older byte-level drain neither declares the thread track before its first event nor interns counters against the service's one allocator, so a hand-rolled composition could emit an event whose track or counter descriptor the consumer never saw, or advance the shared tail past evidence the output never accepted. The user ring is untrusted writable memory, so the label cannot come from its bytes, and invalid evidence stops the drain rather than being silently skipped, exactly as in the kernel compositions. The behavior tests prove end-to-end export through a real producing thread end, declaration ordering and exactly-once emission under partial backpressure, service-wide counter interning, malformed evidence, timestamp regression and replacement-service resumption; the scale benchmark measures composed steps on a 65,536-record ring over a long exported history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 201, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
