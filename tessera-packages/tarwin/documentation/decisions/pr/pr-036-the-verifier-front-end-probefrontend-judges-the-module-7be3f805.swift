import DocKit

/// DocKit conversion of `PR-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-036 — The verifier front end (ProbeFrontend) judges the module the Swift compiler prints…", path: "tarwin/decisions/pr/pr-036-the-verifier-front-end-probefrontend-judges-the-module-7be3f805")
enum DecisionPR036TheVerifierFrontEndProbefrontendJudges7BE3F805 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The verifier front end (`ProbeFrontend`) judges the module the Swift compiler prints (`-emit-ir`), not the source and not the machine code. Only code the entry reaches is judged. Control flow must be reducible; a loop is bounded only by a counter with one constant step tested, on every way round, against a limit that does not change in the loop, without wrapping; value ranges come from masks, remainders, minimums, loop counters and dominating comparisons. Memory may be read and written only inside constant-size stack slots of the entry block, read from private constants, and read from the context in whole lanes; a function's only pointer parameter is the context. Everything else (inline assembly, target intrinsics, integer-pointer conversion, indirect calls, allocation, reference counting, recursion, vectors, floating point, atomics, unresolved symbols) is refused with the function and line.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires static bounds and a restricted profile; the compiler's module is the last form in which types, loops and call targets are still explicit, and it is the same for all three architectures. Refusing whatever is not proven keeps the analysis small enough to audit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 369, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
