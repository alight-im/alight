import DocKit

/// DocKit conversion of `VM-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-012 — tvmm virtio-blk exposes at most 64 request queues and 128 total descriptor segments per…", path: "tarwin/decisions/vm/vm-012-tvmm-virtio-blk-exposes-at-most-64-request-19403eeb")
enum DecisionVM012TvmmVirtioBlkExposesAtMost19403EEB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-blk exposes at most 64 request queues and 128 total descriptor segments per request, with SIZE_MAX bounded by the device-wide 1 MiB pinned-I/O limit and BLK_SIZE set to 4 KiB. SIZE_MAX, SEG_MAX and BLK_SIZE are always offered; RO, FLUSH, MQ, DISCARD and WRITE_ZEROES are offered only for backing capabilities, queues above zero cannot be enabled until MQ is negotiated, and optional commands are answered UNSUPP when their feature was not negotiated. Geometry, CONFIG_WCE, lifetime, secure erase and zoned mode are not offered. Discard alignment is conservatively published as eight 512-byte sectors. Backing reads are buffered before publication, every discard/write-zeroes range is validated before host effects, and host operations are atomic at the device boundary: `.wait` is definite pre-transition backpressure retaining the descriptor head for a continuation retry, while `.completed` owns the whole batch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires multi-queue virtio-blk with discard and write-zeroes but does not choose queue/segment limits, optional feature profile, alignment or backpressure ownership. Fixed limits are required for bounded resource use; conservative 4 KiB alignment matches the memory-object granularity without forbidding narrower backing operations. Omitting unrelated optional surfaces keeps the device exact rather than fabricating geometry, lifetime or zoned behavior. Atomic backpressure is required because a partially consumed write or range batch would make retry ownership ambiguous even though virtio permits indeterminate per-segment failure after a definite host error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1210, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
