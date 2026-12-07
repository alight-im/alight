import DocKit

/// DocKit conversion of `DV-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-041 — Virtio-input configuration reads are serialized select/subsel writes followed by one…", path: "tarwin/decisions/dv/dv-041-virtio-input-configuration-reads-are-serialized-select-41750623")
enum DecisionDV041VirtioInputConfigurationReadsAreSerialized41750623 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-input configuration reads are serialized select/subsel writes followed by one exact-size union read (the device has no generation counter), and buffers are submitted only in nonzero whole multiples of the 8-byte wire record (bounded at 64 KiB), with event and status queues direction-separated, many independent live buffers per queue, out-of-order completion and exact independent cookies. Device-reported written counts are clamped to the granted buffer before decode, trailing partial records are dropped, an impossible or repeated descriptor completion breaks the queue closed without forgetting other pins, and reset/completion does not release a pin until its exact cookie's synchronous DMA drain succeeds. The driver validates but never interprets event types/codes or force-feedback semantics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio-input specification fixes the configuration layout, selector write protocol and 8-byte record layout but not the driver-side buffer lifetime or malformed-completion policy. Serialized selector access is required because there is no snapshot generation; whole-record buffers prevent a partial trailing event from being presented as input, exact-cookie drain-before-release follows Tarwin §19.4's no-deferred-invalidating DMA rule, and leaving semantics to the input subsystem avoids inventing meaning in the transport driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1149, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
