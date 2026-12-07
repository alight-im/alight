import DocKit

/// DocKit conversion of `AC-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-017 — Acceptance conformance tests read the normative Tarwin.md section 32, section 34.1…", path: "tarwin/decisions/ac/ac-017-acceptance-conformance-tests-read-the-normative-tarwin-md-89bb9088")
enum DecisionAC017AcceptanceConformanceTestsReadTheNormative89BB9088 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Acceptance conformance tests read the normative `Tarwin.md` section 32, section 34.1, section 34.2, section 12.11 and section 23.8 tables plus the section 27.4 probe-overhead sentence directly and require every table row or target to map onto the controller's sealed limit, functional-case or budget definitions, including exact comparative ratios, hypervisor/probe targets and interactive-target ceilings. Decimal text and `2^n` spellings are interpreted exactly rather than through floating point.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification does not define how the machine-readable lab contract is kept synchronized with its normative tables. Deriving the expected population from the spec in the harness tests prevents a row or numeric target from being added, removed or changed while the adapter definitions silently retain the old contract; exact integer parsing preserves the section 32 boundary semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 496, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
