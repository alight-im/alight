import DocKit

/// DocKit conversion of `OB-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-004 — User trace ring records are fixed at 256 bytes: version/kind header, Monotonic…", path: "tarwin/decisions/ob/ob-004-user-trace-ring-records-are-fixed-at-256-1fff2b34")
enum DecisionOB004UserTraceRingRecordsAreFixed1FFF2B34 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User trace ring records are fixed at 256 bytes: version/kind header, Monotonic timestamp, value or flow id, category at most 64 bytes, name at most 128 bytes and the remaining bytes for opaque encoded arguments. The Perfetto exporter requires valid UTF-8 category/name, service-interned counter tracks, fixed64 flow ids and emits undecoded argument bytes as a lossless hexadecimal `args` debug annotation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera specifies shared-page disablement but no record layout or key/value schema for trace arguments. A fixed record preserves the no-syscall hot path, service interning prevents user-controlled track UUID authority, and hex export loses no bytes without inventing schema meaning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 394, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
