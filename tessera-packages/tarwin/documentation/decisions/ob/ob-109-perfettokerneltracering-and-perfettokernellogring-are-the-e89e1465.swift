import DocKit

/// DocKit conversion of `OB-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-109 — PerfettoKernelTraceRing and PerfettoKernelLogRing are the export composition boundaries…", path: "tarwin/decisions/ob/ob-109-perfettokerneltracering-and-perfettokernellogring-are-the-e89e1465")
enum DecisionOB109PerfettokerneltraceringAndPerfettokernellogringAreTheE89E1465 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PerfettoKernelTraceRing` and `PerfettoKernelLogRing` are the export composition boundaries of OB-106's service rings. Each owns one ring cursor and one service-allocated Perfetto track declaration, emits that declaration exactly before the track's first accepted event, and propagates output backpressure into the ring sink so the shared tail moves only after the complete event packet is accepted. Kernel trace records are decoded again as §28.2 events after canonical wire parsing; a semantically impossible event or a timestamp regression is invalid evidence and is neither exported nor consumed. A kernel log exports as an instant event whose category is `tessera.kernel.<log category>` and whose name is the log level, with numeric category, level and truncation annotations. Valid UTF-8 message bytes are the `message` string annotation; bytes that are not valid UTF-8, including a scalar cut by truncation, are the lossless lowercase-hex `message hex` annotation instead.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-106 proved ring consumption and the Perfetto drain proved packet encoding, but composing them by hand separated ring acceptance from output acceptance. That ordering is not an implementation detail: if a ring tail advances after validation but before the export stream accepts the packet, ordinary service backpressure permanently loses the boot evidence the ring protocol exists to preserve. Emitting the declaration inside the same bounded step also removes the otherwise repeated and easy-to-invert requirement that a track be declared before its first event but only once. Log bytes are untrusted shared-memory evidence rather than guaranteed Unicode, so valid UTF-8 is exported readably while invalid bytes remain exact instead of being replaced or making the whole entry malformed. The behavior tests prove end-to-end shared-ring export, declaration ordering, tail backpressure, malformed evidence and non-UTF-8 losslessness; the scale benchmarks measure composed export steps on 64-record and 65,536-record rings after 20,000 records of history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3107, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
