import DocKit

/// DocKit conversion of `PR-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-015 — Probe-map object creation uses one canonical ProbeMapBackingPlan for copies, entry…", path: "tarwin/decisions/pr/pr-015-probe-map-object-creation-uses-one-canonical-d355bf8c")
enum DecisionPR015ProbeMapObjectCreationUsesOneD355BF8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe-map object creation uses one canonical `ProbeMapBackingPlan` for copies, entry count and exact pinned byte extent. The plan is validated before allocation or clearing callbacks; array, per-CPU-array, hash-table and ring owners require exactly that extent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires probe maps to be kernel objects with fixed capacities but does not define where their storage size is calculated. Recomputing it independently in object creation, attachment accounting and each backing owner can disagree or overflow at the 2^24-entry/4,096-CPU limits. A single division-first validated plan makes the fixed object extent exact while performing no storage side effect for an invalid shape, CPU count or quota.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 346, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
