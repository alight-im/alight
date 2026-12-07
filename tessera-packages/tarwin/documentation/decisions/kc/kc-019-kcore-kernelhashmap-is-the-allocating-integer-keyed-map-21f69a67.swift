import DocKit

/// DocKit conversion of `KC-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-019 — kcore KernelHashMap is the allocating integer-keyed map for values that cannot carry an intrusive link.", path: "tarwin/decisions/kc/kc-019-kcore-kernelhashmap-is-the-allocating-integer-keyed-map-21f69a67")
enum DecisionKC019KcoreKernelhashmapIsTheAllocatingInteger21F69A67 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore `KernelHashMap` is the allocating integer-keyed map for values that cannot carry an intrusive link. It is open-addressed with linear probing over a power-of-two table held in one allocation (keys, values, occupancy bytes), is kept at most three quarters full, starts at eight slots and doubles. Removal shifts the following run back instead of leaving tombstones. Keys are mixed with `kernelMix64` and a per-map seed. The allocator and allocation context are arguments of `reserveCapacity` and `update`; a refused growth leaves the map unchanged and is reported as `allocationFailed`; replacing never allocates; the table never shrinks; dropping a map that still owns a table traps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 requires collections that never allocate implicitly and names none beyond lists and trees; `KernelVector` and the intrusive table (KC-013) do not cover a keyed map of plain values. One allocation and linear probing keep a lookup to one cache line in the common case. No tombstones means lookup cost depends only on the load, not on removal history, so a long-lived table does not degrade. The seed keeps a caller who chooses keys from building long probe runs. Growth moves every entry, so code that needs a bounded update reserves first.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1675, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
