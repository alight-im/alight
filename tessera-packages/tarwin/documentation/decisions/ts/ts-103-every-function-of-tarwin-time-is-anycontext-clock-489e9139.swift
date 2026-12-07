import DocKit

/// DocKit conversion of `TS-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-103 — Every function of tarwin-time is @AnyContext: clock reads, timer arming, cancellation…", path: "tarwin/decisions/ts/ts-103-every-function-of-tarwin-time-is-anycontext-clock-489e9139")
enum DecisionTS103EveryFunctionOfTarwinTimeIs489E9139 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every function of `tarwin-time` is `@AnyContext`: clock reads, timer arming, cancellation and expiry, CPU-time accounting and time-page publication never sleep and take no sleeping lock, because the timer interrupt and the scheduler's switch path call them. The package is compiled with strict memory safety; the four types that hold caller-pinned storage (`OneShotTimers`, `ProcessCPUTime`, `TimePageWriter`, `TimePageReader`) are `@safe`, and each function that touches the storage states its invariant once, above the function. `tests/check-kernel-profile.sh` compiles the package for Embedded aarch64, x86-64 and RISC-V, so each architecture's timer veneer is checked, runs `tarwin-kernel-check` on each, refuses unwind tables in each object and refuses floating-point or vector registers in the aarch64 object.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.1 rule 3 makes Sleepable the default, which would forbid every interrupt-path caller, so the context has to be declared; §17 has no operation that waits. A function-level invariant comment is the scope decision KC-022 allows, and the accesses of one function share one argument (the index was checked, or came from the queue's own heap or free list). The machine-code register check follows KC-023, which defines it for aarch64 only.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1614, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
