import DocKit

/// DocKit conversion of `OB-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-037 — A per-CPU kernel trace ring shared with the trace service is one page-aligned region…", path: "tarwin/decisions/ob/ob-037-a-per-cpu-kernel-trace-ring-shared-with-18d54385")
enum DecisionOB037APerCpuKernelTraceRing18D54385 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A per-CPU kernel trace ring shared with the trace service is one page-aligned region, `KernelTraceRingLayout`, little-endian: bytes `54 4B 54 52`, a 16-bit version (1), the 16-bit record size (32), the 32-bit record capacity and the 32-bit CPU in the first sixteen bytes; the producer head at byte 64, the consumer tail at byte 128 and a lost-event count at byte 192, each a 64-bit word on its own cache line; the OB-009 records from byte 4096. Head and tail count records without wrapping. The kernel zeroes the region before use, publishes the head with release ordering after a record's bytes, keeps its own head and never reads the shared one back, and treats the tail as untrusted: a tail no consumer could have reached makes the ring full. The service refuses a mapping whose header is not this one or whose length does not hold the claimed capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 requires per-CPU rings shared with the trace service and OB-009 fixes the record bytes, but neither defines where the cursors live or what the service maps. A self-describing header lets the service validate a mapping without a side channel; separate cache lines keep the consumer's tail from slowing the producer; whole pages per CPU let each ring be its own Memory object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 427, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
