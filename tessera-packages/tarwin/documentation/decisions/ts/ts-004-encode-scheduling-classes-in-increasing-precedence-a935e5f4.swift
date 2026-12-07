import DocKit

/// DocKit conversion of `TS-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-004 — Encode scheduling classes in increasing precedence (Background through Deadline)…", path: "tarwin/decisions/ts/ts-004-encode-scheduling-classes-in-increasing-precedence-a935e5f4")
enum DecisionTS004EncodeSchedulingClassesInIncreasingPrecedenceA935E5F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encode scheduling classes in increasing precedence (`Background` through `Deadline`); relative priorities −16…15 map monotonically to EEVDF weights 1…32 with base weight 17. Bootstrap deadline admission treats its one CPU as a one-core cluster.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12 gives ordering and bounds but no numeric encoding; the bootstrap CPU has no SMP cluster map yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 522, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
