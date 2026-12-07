import DocKit

/// DocKit conversion of `EX-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-124 — Implement the system-call continuous fuzzer as a host-resident coverage-guided harness…", path: "tarwin/decisions/ex/ex-124-implement-the-system-call-continuous-fuzzer-as-a-ab3f6391")
enum DecisionEX124ImplementTheSystemCallContinuousFuzzerAB3F6391 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Implement the system-call continuous fuzzer as a host-resident coverage-guided harness around the real architecture dispatchers, with fixed-size inputs, four independent mutation populations (call numbers, argument registers, argument blocks and user memory), coverage-earned corpus entries bounded to a fixed maximum, replayable hexadecimal corpus/counterexample evidence, semantic counterexample oracles, scratch-canary and non-result-register preservation checks, and the strict `tarwin-fuzz-health` v1 evidence prefix. The harness models aarch64, x64 and rv64 dispatch in every run; architecture guest runs reuse the same harness and evidence contract rather than a weaker host-only substitute.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires continuous coverage-guided fuzzing of the system-call interface but does not define its representation, oracle or evidence format. A coverage-earned corpus is the standard feedback mechanism; fixed inputs make mutation and counterexample replay exact without changing kernel code; bounding the corpus and avoiding a record of every executed input keep a continuous run bounded. The host harness must execute the same dispatcher implementation it attacks, while the strict health prefix prevents a prose log or one-off seed run from satisfying the continuous requirement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 914, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
