import DocKit

/// DocKit conversion of `MM-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-021 — Memory-object entries reference swap slots by index plus publication nonce.", path: "tarwin/decisions/mm/mm-021-memory-object-entries-reference-swap-slots-by-index-a85f033a")
enum DecisionMM021MemoryObjectEntriesReferenceSwapSlotsA85F033A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-object entries reference swap slots by index plus publication nonce. Swap-out migrates only privately held compressed blocks, writes the encrypted frame before dropping the compressed reference, and swap-in decrypts and decompresses directly to a resident page before retiring one slot reference.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Raw LZ4 frames cannot self-describe, so the ledger carries codec and logical size; the nonce cross-check makes ABA slot reuse harmless. Private-only migration avoids unrepresentable owner enumeration, while clone-shared swap slots use the same explicit refcounting as compressed blocks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 612, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
