import DocKit

/// DocKit conversion of `TS-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-032 — Periodic intra-cluster balancing moves at most one dispatcher-selected ready thread per…", path: "tarwin/decisions/ts/ts-032-periodic-intra-cluster-balancing-moves-at-most-one-180faea4")
enum DecisionTS032PeriodicIntraClusterBalancingMovesAt180FAEA4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Periodic intra-cluster balancing moves at most one dispatcher-selected ready thread per invocation, using the same exact migration snapshot, import/ledger preflight and rollback discipline as wake migration. Running threads are not machine-frame migrations, sleeping or suspended threads are not load, and frozen ready threads are skipped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires periodic balancing within clusters but does not define the quantum of work or which thread moves. One snapshot per period bounds lock hold time and avoids inventing batch migration semantics; reusing the dispatcher order migrates the thread that would run first rather than an arbitrary queue occupant.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 673, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
