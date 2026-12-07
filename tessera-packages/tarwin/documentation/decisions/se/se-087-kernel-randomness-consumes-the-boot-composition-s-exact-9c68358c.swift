import DocKit

/// DocKit conversion of `SE-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-087 — Kernel randomness consumes the boot composition's exact-once BootEntropySeed only…", path: "tarwin/decisions/se/se-087-kernel-randomness-consumes-the-boot-composition-s-exact-9c68358c")
enum DecisionSE087KernelRandomnessConsumesTheBootComposition9C68358C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel randomness consumes the boot composition's exact-once `BootEntropySeed` only through `KernelRandom.establish(policy:consumingBootSeed:hardware:source:generation:)`. The seed words are transcribed explicitly into the 64-byte little-endian order in which the loader transferred them, the supplied owner is erased with volatile stores before generator construction begins, and the temporary byte copy is erased after derivation on every path. The zero owner left by consumption is refused rather than accepted as a replacement seed. Consumption is final even when policy, provenance, generation or hardware evidence refuses construction: such a refusal is terminal boot failure, never permission to retry or to seed a second generator with the same machine secret.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 31 makes the boot seed part of the one kernel ChaCha20 generator and tarwin-boot's BO-122/BO-128 chain moves the seed to kernel randomness exactly once, but the raw-buffer constructor left the returned owner's erasure to every caller. A caller that forgot that final step kept a second persistent copy of the machine secret, while a retry after a refused construction could silently create two streams from one boot seed or one weak zero-seeded stream. Putting the erasure at the randomness boundary makes the ownership transfer part of the operation rather than a convention. Tests: `testBootSeedConsumptionErasesTheTransferredOwnerAndSeedsTheSameStream`, `testRefusedBootSeedConsumptionStillErasesTheTransferredOwner`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 132, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
