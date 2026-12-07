import DocKit

/// DocKit conversion of `SY-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-002 — Mutex owner inheritance is snapshot as both context and precedence.", path: "tarwin/decisions/sy/sy-002-mutex-owner-inheritance-is-snapshot-as-both-context-16bdfae1")
enum DecisionSY002MutexOwnerInheritanceIsSnapshotAs16BDFAE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Mutex owner inheritance is snapshot as both context and precedence. Cancellation recomputes the maximum remaining waiter donation before the scheduler applies it; with no higher waiter the owner returns to its base scheduling state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 gives mutexes priority inheritance. A context-only snapshot cannot restore the owner's precedence after a boosted waiter leaves, while inheritance that never falls would be a permanent priority leak.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 653, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
