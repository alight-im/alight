import DocKit

/// DocKit conversion of `MM-154` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-154 — Compressed memory-object entries carry intrusive exact-block hash chains in their fixed…", path: "tarwin/decisions/mm/mm-154-compressed-memory-object-entries-carry-intrusive-exact-698023d3")
enum DecisionMM154CompressedMemoryObjectEntriesCarryIntrusive698023D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compressed memory-object entries carry intrusive exact-block hash chains in their fixed page-entry records, with one bucket head distributed through every entry slot and preserved independently of payload state. Compression links an entry; copy-on-write cloning links the clone's independent pool reference; recompression rekeys it; decompression, swap publication, decommit, volatile discard, rollback and destruction unlink it. The bounded 64-slot compressed segment selects cold blocks coldest-first, and owner resolution uses the exact hash chain while publishing probe counts as scale evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6/§13.7 require cold compressed pages to be recompressed or swapped under pressure, while Tarwin's performance rule forbids candidate selection and swap retry from scanning resident, file, physical or empty object history. §8.2 forbids implicit allocation, so bucket heads and chain links live in caller-owned page entries. Write-through shared slices never join because they do not own another compressed-block reference; copy-on-write clones do because each entry explicitly retains one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1243, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
