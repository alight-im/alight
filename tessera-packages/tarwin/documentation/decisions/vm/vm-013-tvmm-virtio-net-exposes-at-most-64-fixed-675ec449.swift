import DocKit

/// DocKit conversion of `VM-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-013 — tvmm virtio-net exposes at most 64 fixed RX/TX queue pairs and 128 total descriptor…", path: "tarwin/decisions/vm/vm-013-tvmm-virtio-net-exposes-at-most-64-fixed-675ec449")
enum DecisionVM013TvmmVirtioNetExposesAtMost675EC449 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-net exposes at most 64 fixed RX/TX queue pairs and 128 total descriptor segments per packet, with no control virtqueue, mergeable RX buffers, UDP fragmentation offload, ECN marking, RSS or hash reports. MAC, MTU, STATUS, CSUM and HOST_TSO4/6 are offered according to the VM-scoped link profile; TSO requires CSUM, and pairs above zero cannot be enabled until MQ is negotiated. The modern 12-byte header is used. RX accepts exactly one complete frame into device-writable memory, while TX accepts only driver-readable memory. Unsegmented NEEDS_CSUM packets are checksummed before host handoff; TSO packets are validated and handed to the host as one segmented-packet description rather than being fragmented in the device. Host link ownership is atomic: `.wait` is definite pre-transition backpressure retaining the descriptor head for a readiness continuation, while `.completed` transfers the entire frame or description exactly once even if the network later drops it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires multi-queue virtio-net with checksum and TSO offloads but does not choose queue-pair limits, optional control surfaces or host starvation ownership. A fixed pair count is exact because there is no control queue through which steering could be changed. Omitting mergeable buffers and advanced hash surfaces avoids fabricated buffering semantics; handing TSO metadata to the grant-scoped host link preserves segmentation ownership instead of silently copying large packets in the device model. Network transmission has no virtio status byte, so acceptance — not physical delivery — is the only possible completion boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1212, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
