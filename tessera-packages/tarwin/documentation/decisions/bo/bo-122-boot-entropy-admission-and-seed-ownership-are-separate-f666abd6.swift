import DocKit

/// DocKit conversion of `BO-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-122 — Boot entropy admission and seed ownership are separate evidence in…", path: "tarwin/decisions/bo/bo-122-boot-entropy-admission-and-seed-ownership-are-separate-f666abd6")
enum DecisionBO122BootEntropyAdmissionAndSeedOwnershipF666ABD6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot entropy admission and seed ownership are separate evidence in `EarlyBootComposition`. `admitBootEntropy` returns no seed: admission proves the immutable handoff words nonzero, stores the secret in the composition's fixed storage and publishes only `bootEntropyAdmitted` and `bootEntropySeedHeld`. `takeBootEntropySeed` remains the exact-once transfer to kernel randomness, but completing it erases the composition's stored words through volatile stores before the consumer's copy is returned, so the composition does not retain a second persistent owner of the machine secret. Heap establishment gates on `bootEntropyAdmitted`, not on continued possession of the secret, because randomness must consume the seed before drawing the allocator range whose base heap establishment validates. A second take remains `bootSeedAlreadyTaken`, re-admission after the take remains `bootEntropyAlreadyAdmitted`, and a heap established after the exact-once consumption is the required ordering rather than missing-artifact evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.6 and 31 make boot entropy a machine secret with exact ownership, while heap establishment happens only after kernel randomness has consumed the seed. Keeping the seed inside the composition after handout would retain a second persistent owner; gating the later heap transition on possession rather than admission would make the required ordering impossible. Separating evidence from secret ownership preserves both orderings. Tests: `EarlyBootCompositionTests` admission, exact-once handout and heap-ordering cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 183, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
