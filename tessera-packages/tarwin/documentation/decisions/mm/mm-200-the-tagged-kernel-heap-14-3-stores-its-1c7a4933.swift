import DocKit

/// DocKit conversion of `MM-200` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-200 — The tagged kernel heap (§14.3) stores its tags on the memory.", path: "tarwin/decisions/mm/mm-200-the-tagged-kernel-heap-14-3-stores-its-1c7a4933")
enum DecisionMM200TheTaggedKernelHeap1431C7A4933 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The tagged kernel heap (§14.3) stores its tags on the memory. `MemoryTagPlatform` (`HeapZone.swift`, formerly `MemoryTagEntropy`) is the platform's tagging as two C-convention functions and a context: `draw`, a random tag, and `store(address, length, tag)`, which puts a tag on every 16-byte granule of a range given by its untagged address. `HeapArena`, `LargeObjectAllocator` and `TarwinKernelAllocator` take it as `tags:` and a heap with policy `synchronousMTE` is refused without it. A slot or large payload gets its first tag, drawn and stored, before the first pointer to it is returned, and a new one, drawn and stored, inside `free`; a reused slot or extent is not stored again, since it is reused only at the same address and size. The heap reaches its own memory (zero fill, the copy of a reallocation) through untagged addresses, which the platform leaves unchecked: on aarch64 the match-all tag of TCMA1 (AR-036). So `HeapTags.allocationTag(at:random:replacing:)` never yields the tag the untagged address itself carries (15 in the kernel half, 0 in the user half) and never the tag being retired: the draw is kept when it is neither, else the first of `draw ^ 1`, `draw ^ 2` that is neither. Fifteen tags remain for a first allocation and fourteen for a retag. The composition binds `store` to the architecture's tag store (`armMTEStoreTagGranule` per granule or `armMTEZeroMemoryAndTag`) and `draw` to its generator.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.3 says the heap "is tagged with random tags, retagged on free, and checked synchronously". The heap kept each tag in its slab record and in the pointer and compared them when the pointer came back to `free`, so the processor had nothing to check: on an MTE machine with kernel checking on, every access through a returned pointer would have faulted against untagged memory, and a stale pointer was caught only at a second free, not at its use. Storing at free rather than at the next allocation closes the window in which a freed pointer still works. A pointer whose tag equals the untagged address's would be match-all and never checked, which a draw of 15 produced one time in sixteen. Tests `HeapMemoryTagTests` decide every access against the tags the heap stored, as the processor would; the store is one call per first issue and per free, whatever the heap holds. The on-target case `allocator.zero-tag-quarantine` observes the stored tag on the three QEMU machines, none of which enforces tags.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1709, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
