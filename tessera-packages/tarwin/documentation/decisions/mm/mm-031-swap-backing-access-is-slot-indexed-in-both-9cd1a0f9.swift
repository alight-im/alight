import DocKit

/// DocKit conversion of `MM-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-031 — Swap backing access is slot-indexed in both directions (SwapFrameSink/SwapFrameSource)…", path: "tarwin/decisions/mm/mm-031-swap-backing-access-is-slot-indexed-in-both-9cd1a0f9")
enum DecisionMM031SwapBackingAccessIsSlotIndexed9CD1A0F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap backing access is slot-indexed in both directions (`SwapFrameSink`/`SwapFrameSource`): write-out allocates the ledger slot before asking the backing store for that slot location, and restoration looks up ciphertext per slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.7 gives every swap slot an independent location in the swap file; a single shared output/input buffer cannot represent more than one live slot and silently conflates ciphertext of distinct pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 622, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
