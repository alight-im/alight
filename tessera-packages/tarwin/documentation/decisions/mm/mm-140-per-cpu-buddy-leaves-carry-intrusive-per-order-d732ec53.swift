import DocKit

/// DocKit conversion of `MM-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-140 — Per-CPU buddy leaves carry intrusive per-order availability links in their fixed…", path: "tarwin/decisions/mm/mm-140-per-cpu-buddy-leaves-carry-intrusive-per-order-d732ec53")
enum DecisionMM140PerCpuBuddyLeavesCarryIntrusiveD732EC53 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per-CPU buddy leaves carry intrusive per-order availability links in their fixed metadata, while the buddy set owns caller-supplied per-CPU/use/order head slots. Exact-address release lookup hashes the 256 KiB leaf-slot index; a 1 MiB (16 KiB-page) leaf is linked once into each of its four constituent slot chains using encoded replica nodes. Assignment, allocation and release resynchronize only the touched leaf, and remote fallback is bounded by the §32 CPU count rather than memory size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires a buddy allocator with per-CPU page lists and boot-sized contiguous reserves, while Tarwin's performance rule forbids allocation or release cost proportional to unrelated memory. §8.2 forbids implicit allocation, so both list links and exact-lookup collision nodes must live in fixed caller-owned metadata. Encoding replica nodes lets 16 KiB-page leaves serve interior-page frees without guessing page size or creating duplicate-node cycles when small hash tables collide.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1229, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
