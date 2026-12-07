import DocKit

/// DocKit conversion of `OB-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-011 — A user trace producer writes all 256 bytes of its fixed record on every event.", path: "tarwin/decisions/ob/ob-011-a-user-trace-producer-writes-all-256-bytes-face68dd")
enum DecisionOB011AUserTraceProducerWritesAllFACE68DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A user trace producer writes all 256 bytes of its fixed record on every event. Bytes after the declared category, name and arguments are zero padding, and the service rejects a record with nonzero padding. Record shape is the exact LibTessera operation rather than a generic event bag: begin, instant and end carry a zero scalar value; end carries no name or arguments; counter carries its value but no argument payload; flow carries its flow identifier and phase but no argument payload.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 28.2 requires fixed per-thread rings without defining padding. Writing only the used prefix would leave bytes from a prior record inside the shared slot, creating a cross-event disclosure and making canonical validation impossible. Restricting value, name, phase and argument presence to the exact LibTessera call prevents unused wire fields from becoming covert or accidentally exported payloads while preserving every operation's real data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 401, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
