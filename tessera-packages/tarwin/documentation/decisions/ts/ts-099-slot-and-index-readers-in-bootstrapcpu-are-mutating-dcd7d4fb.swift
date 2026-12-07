import DocKit

/// DocKit conversion of `TS-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-099 — Slot and index readers in BootstrapCPU are mutating, and the slot table addresses a…", path: "tarwin/decisions/ts/ts-099-slot-and-index-readers-in-bootstrapcpu-are-mutating-dcd7d4fb")
enum DecisionTS099SlotAndIndexReadersInBootstrapcpuDCD7D4FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Slot and index readers in `BootstrapCPU` are `mutating`, and the slot table addresses a slot through an exclusive access (`unsafeAddress`/`unsafeMutableAddress`). `forEachOccupiedSlot` is the one shared-borrow reader, kept for auditors, and reads only identities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A shared borrow of the inline tier, or a coroutine accessor over the two tiers, is compiled as a copy of the whole 15 KiB inline tier per field read (measured: 86 µs per dispatch instead of 50 ns); a pointer escaped from a shared borrow is undefined behavior the optimizer miscompiled.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1610, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
