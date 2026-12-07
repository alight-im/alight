import DocKit

/// DocKit conversion of `MM-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-143 — Swap publication slots form an intrusive free list in their fixed ledger metadata.", path: "tarwin/decisions/mm/mm-143-swap-publication-slots-form-an-intrusive-free-list-4996f653")
enum DecisionMM143SwapPublicationSlotsFormAnIntrusive4996F653 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap publication slots form an intrusive free list in their fixed ledger metadata. Publication pops the free-list head and final-reference retirement pushes the retired record back onto it; nonce allocation remains monotonic and independent of slot reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.7 requires bounded encrypted swap publication while Tarwin's performance rule forbids publication cost proportional to unrelated active swap slots. §8.2 forbids implicit allocation, so the free list must live in caller-owned slot metadata. Reusing a slot is safe because the per-boot XChaCha nonce, not the slot number, is the cryptographic uniqueness boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1232, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
