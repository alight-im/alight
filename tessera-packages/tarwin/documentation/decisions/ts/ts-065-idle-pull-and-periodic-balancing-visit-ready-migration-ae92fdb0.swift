import DocKit

/// DocKit conversion of `TS-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-065 — Idle pull and periodic balancing visit ready migration candidates in dispatcher order…", path: "tarwin/decisions/ts/ts-065-idle-pull-and-periodic-balancing-visit-ready-migration-ae92fdb0")
enum DecisionTS065IdlePullAndPeriodicBalancingVisitAE92FDB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Idle pull and periodic balancing visit ready migration candidates in dispatcher order until one can legally migrate. Candidate-specific placement, admission, ledger or destination rejection defers to the next candidate; machine-frame migration failure remains terminal for that operation. Idle pull retires an unusable donor only in the caller-private queue scratch and reruns the section-12.8 cluster-first then system-wide donor choice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 fixes donor ordering and movable-work migration but does not say what happens when the dispatcher's best ready thread cannot use the chosen destination. Trying later candidates preserves dispatcher priority while preventing one ISA-, class- or reservation-ineligible thread from stranding movable work behind it. A machine-frame move is the architecture ownership operation whose failure already has atomic rollback semantics, so it is not speculative candidate preflight; scratch donor retirement is visit state and never mutates scheduler queues.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1426, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
