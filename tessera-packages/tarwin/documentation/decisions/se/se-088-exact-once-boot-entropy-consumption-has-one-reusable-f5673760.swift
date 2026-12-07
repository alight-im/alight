import DocKit

/// DocKit conversion of `SE-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-088 — Exact-once boot-entropy consumption has one reusable transcription boundary…", path: "tarwin/decisions/se/se-088-exact-once-boot-entropy-consumption-has-one-reusable-f5673760")
enum DecisionSE088ExactOnceBootEntropyConsumptionHasF5673760 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exact-once boot-entropy consumption has one reusable transcription boundary, `KernelRandom.withConsumedBootSeedBytes(consuming:_:)`, for compositions whose generator construction is larger than the core `KernelRandom` initializer. The boundary transcribes the owner's words in the loader's byte order, erases the owner with volatile stores before the consumer performs validation or entropy collection, invokes the consumer with the one temporary byte representation, and erases that representation on every return or throw. A zero owner is already consumed and invokes nothing. The hosted random service's `HostedKernelRandom.establish(machine:consumingBootSeed:generation:policy:source:generationPageBytes:)` is therefore a consuming boot operation: invalid generation-page geometry, a missing hosted entropy instruction, failed first collection or refused policy/provenance/generation all produce nil only after ownership has been consumed, never permission to present the seed again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-087 fixed exact-once consumption for the core generator, but the portable hosted service accepted only a raw boot-seed buffer. A hosted boot composition using that service either had to transcribe and erase the owner a second way or keep a copy outside the transfer boundary, recreating the two-copy and retry hazards at the next layer. Making the consumption boundary composable keeps one implementation of byte order and erasure while allowing the hosted machine's larger construction to fail closed with the same terminal semantics. Tests: `HostedRandomTests.testConsumingBootSeedEstablishesHostedRandomExactlyOnce`, `HostedRandomTests.testRefusedHostedConstructionConsumesBootSeed`, `RandomTests.testConsumedBootSeedUseThrowsAfterOwnerErasureAndZeroInvokesNothing`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3126, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
