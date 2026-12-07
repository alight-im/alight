import DocKit

/// DocKit conversion of `NET-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-125 — The multipath pipe's receive plane runs over fixed memory established at pipe creation…", path: "tarwin/decisions/net/net-125-the-multipath-pipe-s-receive-plane-runs-over-c557ad10")
enum DecisionNET125TheMultipathPipeSReceivePlaneC557AD10 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multipath pipe's receive plane runs over fixed memory established at pipe creation: one creation-sized out-of-order byte ring and 32 run words. First-subflow adoption narrows the position-indexed reassembly window inside that memory before input rather than growing it lazily; ordered output and held reassembly bytes are both fixed-memory occupancy charged against the session ReceiveBuffer. A mapping outside the adopted window is dropped whole for retransmission, growth beyond creation memory is refused and late resizing that would rewrite live reassembly state is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-124 fixed the send plane, but the receive plane still reached a growing array wrapper, so connection-level memory occupancy and backpressure did not match the kernel-plane ownership contract. Fixed storage makes reassembly capacity explicit at creation, keeps adoption from silently widening the negotiated window and leaves `MpSendPlane`, `MpReceivePlane` and `MpScheduler` only as hosted test bridges. Tests: `MpPipe` fixed-capacity, adoption and window-refusal cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 54, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
