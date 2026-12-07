import DocKit

/// DocKit conversion of `DV-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-136 — Virtio-blk multi-queue is feature bit 12 (virtioBlockMqFeature); it has no dependent features.", path: "tarwin/decisions/dv/dv-136-virtio-blk-multi-queue-is-feature-bit-12-39e3f913")
enum DecisionDV136VirtioBlkMultiQueueIsFeature39E3F913 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-blk multi-queue is feature bit 12 (`virtioBlockMqFeature`); it has no dependent features. `BlockConfiguration.queueCount` is the device's exact `num_queues` when multi-queue was negotiated and exactly one otherwise: the field sits at configuration bytes 34-35, is read inside the same generation-consistent snapshot as capacity and the segment/range limits, extends the minimum window to 36 bytes only when neither discard nor write-zeroes already reaches further, and a zero count with the feature negotiated refuses the whole snapshot as malformed. Without the feature the bytes at that position are never read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §20.1 requires one block ring pair per hardware queue and the QEMU reference machine exposes virtio-blk multi-queue (§31), but the driver previously had no validated evidence of how many hardware queues a device exposes: guessing a count would either strand device parallelism or publish rings a device cannot serve. The virtio specification makes `num_queues` part of the configuration contract only when VIRTIO_BLK_F_MQ is negotiated, so reading it in any other case would attribute meaning to undefined bytes. The composition still chooses how many of the exposed queues to use — never more than this count — and owns queue-pair creation, interrupt binding and per-queue `VirtioBlockReplayQueue` instances, all of which are already per-queue machinery. `BlockQueueConfigurationTests` covers exact counts, the single-queue fallback, zero-count and short-window refusal, no read without the feature, generation-consistency retried once and never, and survival beside the range-limit fields.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2858, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
