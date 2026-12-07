import DocKit

/// DocKit conversion of `EX-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-119 — Virtio-net receive checksum offload is the first driver consumption of ring offload metadata.", path: "tarwin/decisions/ex/ex-119-virtio-net-receive-checksum-offload-is-the-first-6ae33254")
enum DecisionEX119VirtioNetReceiveChecksumOffloadIs6AE33254 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-net receive checksum offload is the first driver consumption of ring offload metadata. The driver negotiates only VIRTIO_NET_F_GUEST_CSUM in addition to MAC/STATUS/MTU, treats either NEEDS_CSUM or DATA_VALID as device-validated checksum evidence, ignores unsupported virtio flag bits as the virtio specification requires, rejects any segmentation report while no guest segmentation feature is negotiated, and writes Tarwin ring checksum bit 1 only on validated receive completions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin ring metadata already has an exact checksum-validation meaning, and virtio has two wire flags that both establish that meaning without exposing the same representation. Translating validation rather than header representation keeps the kernel contract independent of virtio encoding. Receive checksum is separable from segmentation because virtio makes GUEST_CSUM independently negotiable; adding transmit or coalescing bits before their wire translations exist would advertise unsupported behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 909, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
