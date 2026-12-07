import DocKit

/// DocKit conversion of `PR-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-004 — Probe ring records are fixed at at most 256 bytes and probe rings follow the…", path: "tarwin/decisions/pr/pr-004-probe-ring-records-are-fixed-at-at-most-d9318a50")
enum DecisionPR004ProbeRingRecordsAreFixedAtD9318A50 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe ring records are fixed at at most 256 bytes and probe rings follow the system-wide ring rule of 64 through 65,536 power-of-two entries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 32's ring-entry limit applies to rings to user space; the specification does not bound a probe record's size, so a small fixed maximum keeps one hook hit bounded and copyable without sleeping.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 335, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
