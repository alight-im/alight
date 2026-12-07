import DocKit

/// DocKit conversion of `SE-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-077 — ChaChaStream output is the continuous concatenation of the second halves of successive key-ratcheting blocks.", path: "tarwin/decisions/se/se-077-chachastream-output-is-the-continuous-concatenation-of-the-dc41e519")
enum DecisionSE077ChachastreamOutputIsTheContinuousConcatenationDC41E519 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ChaChaStream` output is the continuous concatenation of the second halves of successive key-ratcheting blocks. A fill that consumes only part of a block leaves the remaining bytes in the generator's exclusive 32-byte pending tail, erasing bytes from that tail as they are delivered; an empty fill neither emits nor advances. The stream reports how many fresh blocks a requested fill will generate, and `KernelRandom` spends exactly that many from the 32,768-block sample budget before mutating state, so a refusal caused by budget exhaustion writes nothing and consumes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31's per-thread and kernel random generators are arbitrary-length byte sources, so one logical output stream may not depend on how callers split their fills. Treating every short fill as a whole block both skips never-emitted output and charges the reseed budget repeatedly for the same block, making failure timing depend on request shape rather than generated blocks. Keeping only a bounded 32-byte tail preserves exact stream behaviour without buffering unbounded output or weakening the key ratchet. Tests: `testChunkedFillsAreTheSameContinuousOutputStream`, `testFreshBlockBudgetFollowsTheContinuousStreamPosition`, `testKernelBudgetChargesBlocksOnlyOnceAcrossSmallFills`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 222, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
