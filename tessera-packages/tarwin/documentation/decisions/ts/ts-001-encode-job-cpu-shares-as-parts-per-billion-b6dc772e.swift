import DocKit

/// DocKit conversion of `TS-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-001 — Encode job CPU shares as parts per billion over fixed windows anchored at the first charge in the window.", path: "tarwin/decisions/ts/ts-001-encode-job-cpu-shares-as-parts-per-billion-b6dc772e")
enum DecisionTS001EncodeJobCpuSharesAsPartsB6DC772E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encode job CPU shares as parts per billion over fixed windows anchored at the first charge in the window. Lower numeric jetsam bands are reclaimed earlier, lower numeric I/O values are lower priority, and QoS ordering uses the `tarwin-sched` class numbers. Child jobs must be within every ceiling at creation, while accounting still walks every ancestor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 names the ceilings but not their encoding, ordering, window shape or creation-time composition; fixed windows and strict narrowing fail closed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 519, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
