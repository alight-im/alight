import DocKit

/// DocKit conversion of `TS-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-021 — Idle-pull donor selection chooses the donor's first quiesced ready thread in ordinary dispatch order.", path: "tarwin/decisions/ts/ts-021-idle-pull-donor-selection-chooses-the-donor-s-18b75460")
enum DecisionTS021IdlePullDonorSelectionChoosesThe18B75460 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle-pull donor selection chooses the donor's first quiesced ready thread in ordinary dispatch order. Sleeping and suspended threads are not load, while running and donated threads require machine or IPC quiescing outside the run-queue snapshot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 says idle CPUs pull work but does not choose which thread migrates. Dispatch order migrates the thread whose latency is most at risk without inventing a second scheduler ordering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 663, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
