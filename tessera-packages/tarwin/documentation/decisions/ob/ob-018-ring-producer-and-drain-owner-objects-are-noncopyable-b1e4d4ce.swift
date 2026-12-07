import DocKit

/// DocKit conversion of `OB-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-018 — Ring producer and drain owner objects are noncopyable.", path: "tarwin/decisions/ob/ob-018-ring-producer-and-drain-owner-objects-are-noncopyable-b1e4d4ce")
enum DecisionOB018RingProducerAndDrainOwnerObjectsB1E4D4CE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring producer and drain owner objects are noncopyable. This applies to the generic trace producer and drain cursors, the kernel/user trace producers and the kernel log producer; a ring's private producer head or service cursor can be moved into its single owner but not duplicated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 28.1 and 28.2 depend on single-writer ring publication and service-owned consumption. Copyable cursor state allowed two owners of the same ring to publish interleaved partial records or release different shared tails, violating the atomic publication and backpressure protocol even when every individual record was canonical. Swift ownership enforcement removes that failure mode at compile time rather than relying on composition comments.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 408, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
