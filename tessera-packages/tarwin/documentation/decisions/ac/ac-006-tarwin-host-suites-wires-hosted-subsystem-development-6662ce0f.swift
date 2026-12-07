import DocKit

/// DocKit conversion of `AC-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-006 — tarwin-host-suites wires hosted subsystem development tests by owning package and exact…", path: "tarwin/decisions/ac/ac-006-tarwin-host-suites-wires-hosted-subsystem-development-6662ce0f")
enum DecisionAC006TarwinHostSuitesWiresHostedSubsystem6662CE0F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-host-suites` wires hosted subsystem development tests by owning package and exact SwiftPM test-target filter, executes selected entries sequentially under `nice -n 10` with `-j 2`, requires a nonzero matched test run, and records only `host-suites.tsv` development evidence. The completeness audit keys coverage by package plus target rather than target name alone, and malformed oversized numeric run counts are unparsable rather than trapping. Related acceptance-catalog keys are traceability input, not coverage claims.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34 names subsystem suites but not a host-side orchestration format while the kernel is incomplete. Running owning tests through one machine-readable registry prevents selective or zero-test invocations from being mistaken for suite execution, while sequential priority-capped execution respects shared build machines. Keeping the output outside the acceptance receipt formats prevents hosted unit evidence from being upgraded implicitly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 485, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
