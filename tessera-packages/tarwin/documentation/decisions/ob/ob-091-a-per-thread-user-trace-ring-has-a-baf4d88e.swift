import DocKit

/// DocKit conversion of `OB-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-091 — A per-thread user trace ring has a canonical shared-memory form (TUTR, version 1): a…", path: "tarwin/decisions/ob/ob-091-a-per-thread-user-trace-ring-has-a-baf4d88e")
enum DecisionOB091APerThreadUserTraceRingBAF4D88E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A per-thread user trace ring has a canonical shared-memory form (`TUTR`, version 1): a page-aligned region whose first page carries magic, version, fixed 256-byte record size, capacity, producer head, consumer tail and dropped count, with records beginning at offset 4096. Capacity is the §32 power-of-two range 64 to 65,536, and the whole region is zeroed before the header is written. The thread publishes head with release ordering after all record bytes; the trace service copies each fixed record once, validates head and that stable snapshot before output, treats sink refusal as backpressure, and publishes tail only after acceptance. The thread identity is kernel/service association state, never bytes in user memory, and a replacement service resumes its cursor from the ring's published tail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 requires LibTessera trace calls to write per-thread rings without system calls but does not define the shared-memory layout or consumer failure ordering. A canonical page-aligned format lets kernel composition and the trace service agree without trusting user-written metadata; zero initialization prevent
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2896, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row ends mid-word before the embedded PD-133 row and has no closing table pipe. No missing text was invented during conversion.
        """#)
    }
}
