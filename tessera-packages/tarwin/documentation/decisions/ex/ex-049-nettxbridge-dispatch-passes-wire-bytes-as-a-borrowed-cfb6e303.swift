import DocKit

/// DocKit conversion of `EX-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-049 — NetTxBridge dispatch passes wire bytes as a borrowed synchronous…", path: "tarwin/decisions/ex/ex-049-nettxbridge-dispatch-passes-wire-bytes-as-a-borrowed-cfb6e303")
enum DecisionEX049NettxbridgeDispatchPassesWireBytesAsCFB6E303 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        NetTxBridge dispatch passes wire bytes as a borrowed synchronous `UnsafeRawBufferPointer`, never as a copied byte array. Copy-mode packets point into the bridge frame pool; referenced packets must resolve through their outstanding pin to exactly the enqueued byte count, and a missing or length-mismatched mapping leaves the packet queued. The pointer is valid only for the transmit call; pin release remains completion-owned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires large sends to transmit without copying. The bridge cannot honestly claim a referenced-pin path while copying that memory at dispatch, and a synchronous borrowed view preserves backpressure and ownership without inventing an escaping lifetime. Contiguous wire emission above the bridge remains a separate gap.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 740, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
