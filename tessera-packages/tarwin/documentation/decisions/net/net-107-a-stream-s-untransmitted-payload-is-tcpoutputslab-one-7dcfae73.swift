import DocKit

/// DocKit conversion of `NET-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-107 — A stream's untransmitted payload is TcpOutputSlab: one TcpOutputRing over byte storage…", path: "tarwin/decisions/net/net-107-a-stream-s-untransmitted-payload-is-tcpoutputslab-one-7dcfae73")
enum DecisionNET107AStreamSUntransmittedPayloadIs7DCFAE73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stream's untransmitted payload is `TcpOutputSlab`: one `TcpOutputRing` over byte storage fixed at creation at the endpoint-standard initial send budget and range-record storage fixed at `TcpConnectionLayout.referenceRecords`. `setSendBufferLimit` may shrink and regrow occupancy inside that byte memory but never past it; a referenced write with no free range record is refused before anything commits and the zero-copy send path copies instead. Withdrawing a source whose ranges cannot be adopted inside the byte ring is refused rather than truncated, so the caller resets the connection exactly as it already did for unreadable memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-106 fixed reference-hold capacity but did not fix the output memory those references describe. The send budget is admission policy, not proof that memory exists; fixed ring storage makes the budget exact without hidden allocation, refusal before commit preserves sequence-space atomicity, and copying when every record is occupied preserves progress because the memory is the sender's own either way. Tests: `TcpOutputSlabTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3113, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
