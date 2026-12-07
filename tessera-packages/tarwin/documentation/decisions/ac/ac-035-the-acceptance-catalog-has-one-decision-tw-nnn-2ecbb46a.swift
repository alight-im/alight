import DocKit

/// DocKit conversion of `AC-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-035 — The acceptance catalog has one decision.TW-NNN case for every row of Appendix B…", path: "tarwin/decisions/ac/ac-035-the-acceptance-catalog-has-one-decision-tw-nnn-2ecbb46a")
enum DecisionAC035TheAcceptanceCatalogHasOneDecision2ECBB46A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The acceptance catalog has one `decision.TW-NNN` case for every row of Appendix B, superseded rows included, and `decisionCasesTrackTheNormativeAppendixBLog` compares the catalog with the table in `Tarwin.md`. The section 32 thread limit has two guest cases: `limits.threads-default` creates threads in a job whose width is what `JobLimits.threadsPerProcess` gives a request that names none, and `limits.threads-policy` in a job whose policy states the ceiling. The ring fuzzer's oracle for a port ring's geometry is a power-of-two count with 64-byte records (section 10.5 rule 1); the 128-byte entry size of A.4 is refused there as any other geometry the port cannot serve.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The catalog had stopped at TW-023 while the log grew to TW-035, so a train could be declared conformant without evidence for twelve decisions; a parity test removes the hand count. Section 32 gives the thread limit as a default and a ceiling, which are two different refusals. A.4 admits two entry sizes for rings in general and section 10.5 fixes the port's, and the fuzzer had been holding the port to the general rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2239, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
