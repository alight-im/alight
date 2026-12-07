import DocKit

/// DocKit conversion of `DV-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-137 — Virtio-net multi-queue is negotiated as CTRL_VQ (bit 17) plus MQ (bit 22), the mask…", path: "tarwin/decisions/dv/dv-137-virtio-net-multi-queue-is-negotiated-as-ctrl-348445f9")
enum DecisionDV137VirtioNetMultiQueueIsNegotiated348445F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net multi-queue is negotiated as CTRL_VQ (bit 17) plus MQ (bit 22), the mask stripping MQ whenever the offer lacks the control queue it depends on. `NetConfiguration.queuePairs` is the validated `max_virtqueue_pairs` of the generation-consistent snapshot — inside the architected 1...0x8000 window or the device is malformed — and exactly one without the feature, whose bytes are never read. `NetQueuePairSteering` is the automatic-receive-steering decision state: one pair in force at negotiation, one outstanding command at a time, the transmit-queue limit following the placed command exactly as §5.1.6.5.6.1 keys it on the available ring rather than the acknowledgement, an accepted count becoming the steering in force, a refusal changing nothing, and malformed completion evidence breaking the device closed. `submitNetControlPairsSet` publishes the exact three-part command (class 4, command 0, little-endian pair count, one device-written acknowledgement byte) only inside the validated maximum; its completion admits exactly one written acknowledgement byte of value 0 or 1.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §21.4 requires one network ring pair per hardware queue and the QEMU reference machine exposes virtio-net multi-queue (§31), so the driver needs exact evidence of the pairs a device offers and the exact command contract that turns them on. The virtio specification makes multiqueue disabled-by-default and keys every transmit ordering rule on the command the driver placed, which makes a small explicit state machine the smallest honest boundary: inferring the limit from the acknowledgement instead would either transmit early (before the device steered) or needlessly serialize expansion behind the control queue. RSS remains unimplemented because it is a separate feature with its own indirection-table contract; automatic steering needs no tables. `NetControlTests` covers negotiation dependency stripping, exact pair-count evidence and its refusals, the exact command bytes and chain shape, completion validation, the specification's transmit ordering across expansion, refusal and disable, and break-on-malformed evidence; `NetConfigurationTests` carries the updated fixture.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2859, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
