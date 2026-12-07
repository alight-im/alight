import DocKit

/// DocKit conversion of `NET-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-109 — TCP emission scratch is TcpSegmentScratchSlab: memory fixed at connection creation…", path: "tarwin/decisions/net/net-109-tcp-emission-scratch-is-tcpsegmentscratchslab-memory-fixed-e04b2909")
enum DecisionNET109TcpEmissionScratchIsTcpsegmentscratchslabMemoryE04B2909 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TCP emission scratch is `TcpSegmentScratchSlab`: memory fixed at connection creation, sized from the path to the largest emission request the sending path can make — the maximum IP/TCP header plus the largest of the path MSS, the conservative Fast Open SYN payload and the segmentation-superframe payload. It never grows; a request beyond it is a sizing proof failure rather than an allocation, and the hosted growing `TcpSegmentScratch` wrapper is retired.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Segment emission needs temporary wire-format memory on every send, but a growing scratch buffer would be an allocation point in the kernel profile. The largest legitimate emission is derivable from the path at creation, so fixed storage sized to it is exact: no correct request can exceed it, and one that does is evidence of a sizing bug rather than a reason to allocate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 243, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
