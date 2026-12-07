import DocKit

/// DocKit conversion of `QE-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-021 — The section 6.6 handoff scenarios are a separate end-to-end harness entry point…", path: "tarwin/decisions/qe/qe-021-the-section-6-6-handoff-scenarios-are-a-78aed094")
enum DecisionQE021TheSection66HandoffScenarios78AED094 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The section 6.6 handoff scenarios are a separate end-to-end harness entry point, `handoff-scenarios.sh`, running tarboot's own raw-payload and Secure Boot UEFI machine suites rather than being folded into the composed-kernel boundary ledger. They validate randomized kernel placement, security-state measurement, the panic-record handoff across reset, framebuffer description and rv64 control-flow integrity handoff with tarboot's boot-path test kernel; the x64 UEFI form stops at the same no-x64-test-kernel boundary as QE-020.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        These are behavioral branches around kernel entry, not positions on the one stage ladder `boundaries.tsv` records, and they need a kernel that reads and reports the handoff fields. Using tarboot's own scenarios keeps the verdict evidence about tarboot and its test kernel; substituting either a harness kernel or the composed kernel (which does not yet implement those checks) would hide the actual subsystem boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2760, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
