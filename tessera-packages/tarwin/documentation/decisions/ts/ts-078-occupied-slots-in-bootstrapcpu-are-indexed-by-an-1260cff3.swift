import DocKit

/// DocKit conversion of `TS-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-078 — Occupied slots in BootstrapCPU are indexed by an exact-match chained hash table over kernel-owned thread IDs.", path: "tarwin/decisions/ts/ts-078-occupied-slots-in-bootstrapcpu-are-indexed-by-an-1260cff3")
enum DecisionTS078OccupiedSlotsInBootstrapcpuAreIndexed1260CFF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Occupied slots in `BootstrapCPU` are indexed by an exact-match chained hash table over kernel-owned thread IDs. The table has 128 buckets for the fixed 64-slot queue, uses the same avalanche mixing as wait-propagation indexes, and stores chain links inside the slots; create/import links exactly once and remove/export unlinks before slot reuse. This refines TS-076's fixed-queue indexing and does not change the queue's capacity or ownership rules.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.6 and 12.8 require wake routing and migration to find the CPU that owns a thread, but do not specify a resident-thread index. Scanning every fixed slot on every CPU made each SMP probe proportional to empty and unrelated resident state; exact-match lookup keeps per-CPU probes bounded by the short collision chain rather than occupancy. Kernel-owned IDs are not attacker-selected, and intrusive links preserve the no-implicit-allocation and Embedded Swift storage rules.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1439, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
