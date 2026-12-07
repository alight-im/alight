import DocKit

/// DocKit conversion of `AC-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-009 — Continuous coverage-guided fuzzing is evidenced as a current health capture from an…", path: "tarwin/decisions/ac/ac-009-continuous-coverage-guided-fuzzing-is-evidenced-as-a-91aca362")
enum DecisionAC009ContinuousCoverageGuidedFuzzingIsEvidenced91ACA362 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Continuous coverage-guided fuzzing is evidenced as a current health capture from an always-on fuzzer of the exact architecture and build under test. The definitions name the mutated syscall/ring dimensions and require active-run identity, coverage and corpus totals, execution count and counterexample state. The pass evidence is a strict `tarwin-fuzz-health` v1 prefix bound to the fresh collection UUID, exact architecture and build, with exactly the listed mutation population enabled, positive decimal counters, zero counterexamples, exact failure vocabulary (`none` or nonrepeated definition-listed failures), `active` true and an explicit terminator before raw output; malformed, extra-population or missing structure is not verified, while explicit unhealth fails even if the result row says pass. A fixed seed corpus, one-off smoke run, host-only run or unresolved listed failure is not a pass. The controller deliberately sets no finite execution-count or duration threshold.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires continuous coverage-guided fuzzing but does not define when such a non-terminating activity passes a train gate. Binding a live health snapshot prevents a one-time fuzz run from masquerading as continuous coverage, while any numeric completion count would contradict the non-terminating requirement and invent a normative threshold the specification does not have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 488, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
