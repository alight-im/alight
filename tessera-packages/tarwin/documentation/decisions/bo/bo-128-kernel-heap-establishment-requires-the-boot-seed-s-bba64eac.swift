import DocKit

/// DocKit conversion of `BO-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-128 — Kernel heap establishment requires the boot seed's exact-once ownership transfer, not…", path: "tarwin/decisions/bo/bo-128-kernel-heap-establishment-requires-the-boot-seed-s-bba64eac")
enum DecisionBO128KernelHeapEstablishmentRequiresTheBootBBA64EAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel heap establishment requires the boot seed's exact-once ownership transfer, not merely boot-entropy admission. `EarlyBootComposition.establishHeap` refuses with exact `bootSeedNotTaken` evidence after `bootEntropyNotAdmitted` and before the IM-044 ordering transition while the composition still owns the seed; successful `takeBootEntropySeed` erases the composition copy, cannot repeat and makes consumption before heap establishment the required order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The allocator-range base and length are caller-supplied evidence of a draw the boot composition did not perform. While the composition retains the seed there is no possible chain by which kernel randomness consumed that seed through the composition, so admission alone cannot authorise the draw; requiring the exact-once handout binds the heap layout to the randomness owner without retaining a second persistent copy of the machine secret. Tests: `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 144, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
