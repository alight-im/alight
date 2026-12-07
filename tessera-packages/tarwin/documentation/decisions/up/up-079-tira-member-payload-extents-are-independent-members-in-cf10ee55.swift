import DocKit

/// DocKit conversion of `UP-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-079 — TIRA member payload extents are independent members in the same bytewise order as the sorted directory.", path: "tarwin/decisions/up/up-079-tira-member-payload-extents-are-independent-members-in-cf10ee55")
enum DecisionUP079TiraMemberPayloadExtentsAreIndependentCF10EE55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TIRA member payload extents are independent members in the same bytewise order as the sorted directory. Archive validation tracks the end of the previous payload from the first member onward and refuses a shared byte, overlap or backward movement even when the extents do not overlap; holes between payloads remain inert padding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The archive format's canonical independent-member layout is what lets each member be verified and extracted as its own artifact. Permitting shared or backward extents would let one byte participate in two members or make the byte order depend on directory mutation rather than canonical archive content, weakening the detached-signature and streaming-consumption boundary. Refusal is validation-only: no partial member is interpreted. Tests: overlapping and backward member layouts are rejected while the canonical archive remains valid.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 24, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
