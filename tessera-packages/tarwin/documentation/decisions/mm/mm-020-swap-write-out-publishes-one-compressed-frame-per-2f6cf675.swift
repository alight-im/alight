import DocKit

/// DocKit conversion of `MM-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-020 — Swap write-out publishes one compressed frame per ledger slot: plaintext is copied into…", path: "tarwin/decisions/mm/mm-020-swap-write-out-publishes-one-compressed-frame-per-2f6cf675")
enum DecisionMM020SwapWriteOutPublishesOneCompressed2F6CF675 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap write-out publishes one compressed frame per ledger slot: plaintext is copied into the swap image and encrypted in place under the frame's unique publication nonce, and read-back decrypts without retiring the slot until the restored frame is safely re-published.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The ledger is frame-granular, so the write/read operations bind nonce, encryption and metadata at the same granularity. Keeping the slot active through restoration means a decompression or memory-shortage failure can never lose the only copy of a swapped page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 611, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
