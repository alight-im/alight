import DocKit

/// DocKit conversion of `TA-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-024 — A lifecycle worker round reports remaining work as the exact end-of-round state of…", path: "tarwin/decisions/ta/ta-024-a-lifecycle-worker-round-reports-remaining-work-as-db28b410")
enum DecisionTA024ALifecycleWorkerRoundReportsRemainingDB28B410 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A lifecycle worker round reports remaining work as the exact end-of-round state of every drain chain, reread through the constant-time chain-head predicates after memory settle, rather than the moment each drain finished. `runUntilIdle` exits early only when that end-of-round state is empty in every chain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Each drain computes its own `remaining` when it finishes, but a round is causal: a footprint violation that still cannot enter job accounting terminates its process in the violation drain, and the termination edge links the death publication only after that round's termination drain has already taken its flag. Trusting the drain-time flags let `runUntilIdle` report idle with a dead process's termination publication still chained, so its scheduler/I/O projection removal (TA-004) never ran and the record could not finish recycling. Rereading the chains rather than reordering the drains preserves TA-004's requirement that death publication follow the standing work of its round; the four predicate reads are constant-time and independent of population. Test: `LifecycleWorkerTests.testFootprintTerminationPublicationDrainsBeforeIdle`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 38, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
