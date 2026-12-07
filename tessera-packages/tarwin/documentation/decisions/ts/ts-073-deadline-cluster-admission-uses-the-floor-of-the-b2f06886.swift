import DocKit

/// DocKit conversion of `TS-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-073 — Deadline-cluster admission uses the floor of the exact rational 90% capacity boundary…", path: "tarwin/decisions/ts/ts-073-deadline-cluster-admission-uses-the-floor-of-the-b2f06886")
enum DecisionTS073DeadlineClusterAdmissionUsesTheFloorB2F06886 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline-cluster admission uses the floor of the exact rational 90% capacity boundary in integer parts per billion, computed with full-width multiplication and division. It never sums nine independently floored tenths; the fractional boundary case therefore admits every integer utilization that is truly at or below 90%, while still failing closed above it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 fixes the 90% cluster utilization rule but not integer rounding in normalized ppb accounting. Flooring the exact boundary is the largest representable integer value that cannot exceed the mandate, and exact wide arithmetic avoids making admissibility depend on firmware capacity magnitude or decimal decomposition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1434, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
