import DocKit

/// DocKit conversion of `TS-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-043 — Process termination effects commit in section 11.5 order: close handles, release…", path: "tarwin/decisions/ts/ts-043-process-termination-effects-commit-in-section-11-5-0e6bd111")
enum DecisionTS043ProcessTerminationEffectsCommitInSection0E6BD111 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process termination effects commit in section 11.5 order: close handles, release memory, notify observers with TERMINATED, then update job accounting. A refused effect stops the sequence before later effects; retrying resumes at the refused step, and completed steps are never repeated or skipped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.5 lists the mandated effects but not partial-failure behavior. Fail-stop resume is the safest fixed-storage kernel rule because destruction cannot be rolled back and skipping an effect would lose authority, memory, notification or accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 869, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
