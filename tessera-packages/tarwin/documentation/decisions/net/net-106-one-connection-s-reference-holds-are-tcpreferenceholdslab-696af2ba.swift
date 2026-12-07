import DocKit

/// DocKit conversion of `NET-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-106 — One connection's reference holds are TcpReferenceHoldSlab: a TcpReferenceHolds table…", path: "tarwin/decisions/net/net-106-one-connection-s-reference-holds-are-tcpreferenceholdslab-696af2ba")
enum DecisionNET106OneConnectionSReferenceHoldsAre696AF2BA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One connection's reference holds are `TcpReferenceHoldSlab`: a `TcpReferenceHolds` table over words fixed at creation at the layout's own `holdRecords` capacity. A full table refuses a further referenced write, which the zero-copy send path already answers by copying; records free as bytes are acknowledged or their sources withdraw. The growing `TcpReferenceHoldQueue` is retired.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21's zero-copy transmission must pin source memory until acknowledgement, but an unbounded hold table would be an allocation point in the kernel profile. Refusing when full and falling back to copying preserves progress without hidden growth because the memory is the sender's own either way, and freeing on acknowledgement or withdrawal keeps the fixed capacity proportional to the bytes genuinely in flight. Tests: `TcpReferenceHolds`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3110, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
