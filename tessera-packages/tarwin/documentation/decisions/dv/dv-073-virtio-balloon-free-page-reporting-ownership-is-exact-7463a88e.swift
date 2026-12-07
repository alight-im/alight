import DocKit

/// DocKit conversion of `DV-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-073 — virtio-balloon free-page reporting ownership is exact at 4 KiB page granularity even…", path: "tarwin/decisions/dv/dv-073-virtio-balloon-free-page-reporting-ownership-is-exact-7463a88e")
enum DecisionDV073VirtioBalloonFreePageReportingOwnership7463A88E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-balloon free-page reporting ownership is exact at 4 KiB page granularity even when the transport coalesces adjacent scatter-gather elements. Reported pages carry their full guest physical addresses rather than the traditional inflate/deflate queue's UInt32 PFN wire form, must not overlap any ballooned, inflating, deflating or already reported page, remain unusable until the exact report operation is acknowledged, and roll back together when atomic queue publication fails. When VIRTIO_BALLOON_F_PAGE_POISON is negotiated, the ledger admits a report only with a caller-supplied preparation callback for every page before publication; without it, acknowledged report memory is uninitialized rather than evidence of prior contents. The same bit makes an acknowledged deflated page unusable until its explicit poison write succeeds; without MUST_TELL_HOST the write may occur inside the exact outstanding deflate operation because virtio permits early reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio specification defines free-page-reporting and page-poison behavior but not the Swift driver ownership boundary. Reusing the traditional queue's UInt32 PFN representation would falsely reject high guest memory even though reporting transfers the pages themselves as scatter-gather memory. Exact acknowledgement ownership is required because the device may discard contents while a report is outstanding, while making poison preparation explicit prevents the optional feature bit from becoming a silent correctness hole; the memory manager still owns the actual page selection, pinning and poison writes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1643, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
