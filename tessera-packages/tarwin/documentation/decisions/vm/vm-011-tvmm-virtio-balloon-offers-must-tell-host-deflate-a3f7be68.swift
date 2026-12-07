import DocKit

/// DocKit conversion of `VM-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-011 — tvmm virtio-balloon offers MUST_TELL_HOST, DEFLATE_ON_OOM and PAGE_REPORTING, but not…", path: "tarwin/decisions/vm/vm-011-tvmm-virtio-balloon-offers-must-tell-host-deflate-a3f7be68")
enum DecisionVM011TvmmVirtioBalloonOffersMustTellA3F7BE68 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-balloon offers MUST_TELL_HOST, DEFLATE_ON_OOM and PAGE_REPORTING, but not the optional statistics, free-page-hinting or page-poison features. The fixed five queue positions are retained; queues two and three refuse enablement, and reporting queue four can be enabled only after feature bit five is negotiated. The backend snapshots negotiated features after a completed common-transport write, outside PCICommon's mutating access. Inflate and deflate commands are nonzero arrays of at most 4,096 little-endian 32-bit PFNs whose pages lie in guest RAM and contain no duplicates. Free-page reports are nonempty sets of device-writable, nonzero, 4 KiB-aligned and pairwise disjoint extents. Host memory transitions are atomic: false means definite pre-transition backpressure and leaves the descriptor head owned by the device for a continuation retry, while true means the whole batch changed ownership. The driver-writable `actual` configuration field commits only as one aligned 32-bit write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 24.2 and 24.3 require ballooning and free-page reporting but do not choose the optional virtio feature set or the ownership boundary under host memory pressure. Omitting unrelated optional features keeps the implemented surface exact rather than fabricating statistics or migration hints. Duplicate or overlapping pages cannot be ownership-transferred twice, so rejecting them is defensive validation rather than trusting a malicious or defective driver. Atomic batch backpressure is the only behavior that neither drops a posted report nor leaves the guest and host disagreeing about memory ownership; fragmentary writes to `actual` cannot represent a committed count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1209, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
