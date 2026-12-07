import DocKit

/// DocKit conversion of `SY-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-001 — Lock-order release is valid only in exact reverse nesting order; adaptive mutex…", path: "tarwin/decisions/sy/sy-001-lock-order-release-is-valid-only-in-exact-ac43135b")
enum DecisionSY001LockOrderReleaseIsValidOnlyAC43135B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lock-order release is valid only in exact reverse nesting order; adaptive mutex spinning is bounded at 64 iterations while the owner is running and zero otherwise.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15 requires order validation and adaptive behavior without specifying either detail. Strict nesting exposes cycle-causing code earlier.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 596, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier SY-001 appears 2 times in the markdown ledger; this is occurrence 1 in source order, preserved as a distinct row.
        """#)
    }
}
