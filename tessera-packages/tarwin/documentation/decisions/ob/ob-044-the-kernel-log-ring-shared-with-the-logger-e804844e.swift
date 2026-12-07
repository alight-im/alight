import DocKit

/// DocKit conversion of `OB-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-044 — The kernel log ring shared with the logger service is one page-aligned region…", path: "tarwin/decisions/ob/ob-044-the-kernel-log-ring-shared-with-the-logger-e804844e")
enum DecisionOB044TheKernelLogRingSharedWithE804844E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel log ring shared with the logger service is one page-aligned region, `KernelLogRingLayout`, little-endian: bytes `54 4B 4C 47`, a 16-bit version (1), the 16-bit record size (288), the 32-bit record capacity and a zero word in the first sixteen bytes; the producer head at byte 64, the consumer tail at byte 128 and a lost-entry count at byte 192, each a 64-bit word on its own cache line; the 288-byte log records from byte 4096. The kernel zeroes the region before use, publishes the head with release ordering after an entry's bytes, never reads the shared head back and treats the tail as untrusted. The service (`KernelLogRingView`) refuses a mapping whose header is not this one or whose length does not hold the claimed capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.1 says kernel log entries reach the logger service through a ring, and OB-016 fixed the drain, but nothing defined what the service maps. The layout is the trace ring's (OB-037) with the log's record, so both services validate and read their rings the same way.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 434, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
