import DocKit

/// DocKit conversion of `TS-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-005 — Arm a deadline thread's first period at its first wake and advance later periods from that release anchor.", path: "tarwin/decisions/ts/ts-005-arm-a-deadline-thread-s-first-period-at-4fb691b1")
enum DecisionTS005ArmADeadlineThreadSFirst4FB691B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Arm a deadline thread's first period at its first wake and advance later periods from that release anchor. Exhausted budget uses interactive precedence while keeping the deadline reservation accounting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 does not name the first release event; periodic anchoring avoids drift and the demotion must not erase admission accounting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 523, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
