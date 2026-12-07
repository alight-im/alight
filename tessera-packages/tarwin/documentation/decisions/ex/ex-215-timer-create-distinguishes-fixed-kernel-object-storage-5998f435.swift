import DocKit

/// DocKit conversion of `EX-215` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-215 — Timer.create distinguishes fixed kernel object-storage exhaustion from Tarwin §32's…", path: "tarwin/decisions/ex/ex-215-timer-create-distinguishes-fixed-kernel-object-storage-5998f435")
enum DecisionEX215TimerCreateDistinguishesFixedKernelObject5998F435 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Timer.create` distinguishes fixed kernel object-storage exhaustion from Tarwin §32's per-process timer quota: an empty timer object pool is `OutOfMemory` (30), while 65,536 live creator-owned timer objects is `QuotaExceeded` (32). `TooManyHandles` (33) is reserved for handle-namespace capacity and is never a timer-pool result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §4 makes `QuotaExceeded` the policy-limit error, while EX-134 already classifies exhaustion of a fixed kernel object pool as memory exhaustion. Timer objects have both limits, so the refusal must name the one actually hit; conflating pool exhaustion with handle capacity makes user-mode retry and diagnostics incorrect. Tests: `TimerSpaceTests.testOneCpuCanUseTheWholePool` and `testClosingTheLastHandleDestroysTheTimer`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3124, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
