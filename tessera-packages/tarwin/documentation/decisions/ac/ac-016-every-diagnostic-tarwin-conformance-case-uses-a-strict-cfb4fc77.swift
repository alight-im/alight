import DocKit

/// DocKit conversion of `AC-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-016 — Every diagnostic.TARWIN-* conformance case uses a strict collection-bound…", path: "tarwin/decisions/ac/ac-016-every-diagnostic-tarwin-conformance-case-uses-a-strict-cfb4fc77")
enum DecisionAC016EveryDiagnosticTarwinConformanceCaseUsesCFB4FC77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every `diagnostic.TARWIN-*` conformance case uses a strict collection-bound `tarwin-diagnostic-health` v1 prefix with exactly one `diagnostic code response` row. The code must be the case under test and the response the exact section 35 response sealed in the definitions archive (`build-error`, process termination, operation refusal, jetsam, boot rejection/fallback/refusal, device-grant refusal, driver restart, feature-unavailable reporting or kernel panic, spelled in machine-readable kebab case). The three build-error diagnostics are evidenced by archiving the exact target cross-compile refusal. Missing, duplicated, mixed-code or malformed structure is not verified; the required code with a wrong observed response fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires every diagnostic code and required response, while section 35 does not define a lab encoding. A pass label beside a diagnostic name cannot prove the mandated response, and combining several diagnostics into one capture cannot attribute responses exactly. Compile-time diagnostics still need target evidence: cross-compiling the negative fixture for the same target build tests the kernel-profile enforcement rather than a host-only approximation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 495, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
