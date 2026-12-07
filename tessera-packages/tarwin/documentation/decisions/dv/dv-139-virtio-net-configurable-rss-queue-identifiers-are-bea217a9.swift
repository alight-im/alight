import DocKit

/// DocKit conversion of `DV-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-139 — Virtio-net configurable RSS queue identifiers are represented as zero-based receive…", path: "tarwin/decisions/dv/dv-139-virtio-net-configurable-rss-queue-identifiers-are-bea217a9")
enum DecisionDV139VirtioNetConfigurableRssQueueIdentifiersBEA217A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net configurable RSS queue identifiers are represented as zero-based receive queue numbers inside the driver and encoded as bits 1...16 of the virtqueue index on the wire. Validation takes the enabled receive-queue count and negotiated pair maximum separately: every indirection and unclassified receive queue must be enabled, the table length must be a nonzero power of two within `rss_max_indirection_table_length`, selected hash bits must be inside the device's supported mask, the key must fit `rss_max_key_size`, and `max_tx_vq` must be a nonzero count no larger than the pair maximum. Capability snapshots below the specification's forty-byte key and 128-entry table minima are malformed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 21.4 requires receive-side scaling, while virtio 1.3 leaves the representation of queue numbers and the composition's enabled-queue evidence to the driver. Keeping zero-based receive queue numbers in the typed interface prevents the wire encoding's bit shift from becoming a matching/steering detail; the exact shift happens once at serialization. The specification requires the command only when RSS is negotiated and forbids unsupported or malformed steering input, so invalid input is refused before any device-visible bytes are written. `NetControlTests` covers negotiation dependencies, generation-consistent capability evidence, exact wire bytes, publication descriptor directions, refusal cases and linear encoding cost at 128 and 1,024 indirection entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2919, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
