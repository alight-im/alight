import DocKit

/// DocKit conversion of `EX-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-104 — Oversized UDP datagrams are carried, never rejected: with interface segmentation…", path: "tarwin/decisions/ex/ex-104-oversized-udp-datagrams-are-carried-never-rejected-with-c482393d")
enum DecisionEX104OversizedUdpDatagramsAreCarriedNeverC482393D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Oversized UDP datagrams are carried, never rejected: with interface segmentation offload they emit as one merged frame for hardware re-segmentation, and without it they expand in software into per-segment wire packets. The merged frame is not valid wire traffic — it exceeds the link MTU by design — and the TX ring entry carries the segmentation bit with the per-segment payload size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 names segmentation as a hardware offload and LibTessera §15 fixes no EMSGSIZE-style datagram limit below the 65507-byte protocol bound. UDP semantics therefore require carrying any datagram up to that bound; the link MTU is a wire constraint the segmentation expansion exists to satisfy, not a send-time rejection. Segment layout follows the hardware train contract — interior segments exactly fill the segment size, only the final may be short — so software expansion and hardware re-segmentation produce identical wire packets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 894, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
