import DocKit

/// DocKit conversion of `BO-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-120 — EarlyBootComposition binds kernel heap establishment to validated boot entropy…", path: "tarwin/decisions/bo/bo-120-earlybootcomposition-binds-kernel-heap-establishment-to-f3805b36")
enum DecisionBO120EarlybootcompositionBindsKernelHeapEstablishmentToF3805B36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition` binds kernel heap establishment to validated boot entropy evidence. `admitBootEntropy` proves the eight seed words of the immutable admitted handoff block are not all zero — the loader's entropy collection fails closed rather than handing over an absent seed, so zero words in an admitted block are exact `zeroBootEntropy` corruption or substitution evidence, never an empty machine secret. Validation is one-shot (`bootEntropyAlreadyAdmitted`), changes no machine state and is therefore not an IM-044 phase, but heap establishment without the artifact is exact `bootEntropyNotAdmitted` evidence: the randomized allocator-range draw has no authority on a machine whose seed was never validated, because nothing proves the draw is not a caller-chosen fixed layout. The seed is handed out exactly once through `takeBootEntropySeed` for the kernel randomness establishment — a take before admission is the same absent-artifact evidence and a second take is exact `bootSeedAlreadyTaken` evidence rather than a second copy of the machine's boot secret in a second owner. The composition never consumes the seed itself: conditioning, reseeding and drawing remain the kernel random generator's own proofs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.6 and 31 make boot entropy and kernel randomness part of trusted establishment but do not state how heap randomisation is bound to that evidence. A heap draw before entropy admission could be caller-chosen rather than machine-secret, while copying the seed into multiple owners would weaken exact ownership. One-shot admission and handout keep the artifact explicit without making the composition consume the seed. Tests: `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 191, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
