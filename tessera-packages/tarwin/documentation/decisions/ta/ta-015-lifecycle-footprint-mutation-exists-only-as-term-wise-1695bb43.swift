import DocKit

/// DocKit conversion of `TA-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-015 — Lifecycle footprint mutation exists only as term-wise publication edges: tarwin-mm…", path: "tarwin/decisions/ta/ta-015-lifecycle-footprint-mutation-exists-only-as-term-wise-1695bb43")
enum DecisionTA015LifecycleFootprintMutationExistsOnlyAs1695BB43 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle footprint mutation exists only as term-wise publication edges: tarwin-mm memory reports through `memoryFootprintChanged`, external owner sums through `setExternalFootprint` and the immutable backing term fixed at admission. There is no raw total-footprint setter: every publication recomposes memory, external, registration and backing terms with saturation, publishes that composition to both pressure victim selection and job accounting, and queues a footprint violation when the job ceiling refuses it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 makes the process footprint the sum of exact terms, and TA-008 through TA-011 made the registration and backing terms part of it. A direct setter that overwrote the record's total with a caller-supplied number and published it to pressure alone could never be exact: it would erase the registration and backing terms from victim selection, bypass job accounting and its violation edge entirely, and diverge the two downstream publications the term-wise edges keep equal. No composition or test ever used that edge; removing it leaves the term-wise publications as the only footprint mutation surface rather than repairing a semantics that has no exact meaning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 131, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
