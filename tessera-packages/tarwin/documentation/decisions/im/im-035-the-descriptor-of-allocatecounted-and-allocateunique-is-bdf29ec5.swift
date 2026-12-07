import DocKit

/// DocKit conversion of `IM-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-035 — The descriptor of allocateCounted and allocateUnique is the address of a…", path: "tarwin/decisions/im/im-035-the-descriptor-of-allocatecounted-and-allocateunique-is-bdf29ec5")
enum DecisionIM035TheDescriptorOfAllocatecountedAndAllocateuniqueBDF29EC5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `descriptor` of `allocateCounted` and `allocateUnique` is the address of a `KernelTypeDescriptor` in the image, whose first word is the address of the type's C-convention destroy function or zero; the allocator calls it once with the object before zeroing the memory. Allocations are charged to job 1, the kernel's own, while no job exists. Before the kernel relies on the heap it runs a startup check on it at every boot (zero fill, distinct memory, small and large placement, exactly-once destruction, weak load after destruction, no immediate reuse, exact charge) and panics if it fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 names the descriptor without defining it, and Embedded Swift has no runtime metadata to stand in for it; one function pointer is all destruction needs and keeps the indirect call's targets enumerable for the §8.3 stack check. The check also gives that indirect call a target in every image, and proves the heap on the machine it serves rather than only on the build host.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2278, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
