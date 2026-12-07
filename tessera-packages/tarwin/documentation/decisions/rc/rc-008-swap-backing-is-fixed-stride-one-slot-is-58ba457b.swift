import DocKit

/// DocKit conversion of `RC-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-008 — Swap backing is fixed-stride: one slot is the logical frame size of the machine's page…", path: "tarwin/decisions/rc/rc-008-swap-backing-is-fixed-stride-one-slot-is-58ba457b")
enum DecisionRC008SwapBackingIsFixedStrideOne58BA457B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap backing is fixed-stride: one slot is the logical frame size of the machine's page size with tags (`frameBytes`), because a compressed frame is never larger than the page it came from, a fixed stride means a slot never moves or resizes, write-out is one encryption into a fixed location, and fragmentation cannot exist when every allocation is the same size. The tail bytes of a well-compressed frame are the price, accepted because swap is the coldest memory there is and denser packing would need a variable allocator over ciphertext.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        tarwin-mm's swap ledger publishes frames into slot-indexed backing without fixing the backing's geometry. MM-230 already keeps authentication out of the file, so the stride pays for nothing but simplicity — and simplicity here is what keeps plaintext sizing decisions away from encrypted storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2946, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
