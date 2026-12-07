import DocKit

/// DocKit conversion of `GP-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-024 — Paravirtual queue teardown is one allocation-free serialized evidence sequencer.", path: "tarwin/decisions/gp/gp-024-paravirtual-queue-teardown-is-one-allocation-free-2a9f3a92")
enum DecisionGP024ParavirtualQueueTeardownIsOneAllocation2A9F3A92 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paravirtual queue teardown is one allocation-free serialized evidence sequencer. In order it polls platform hooks for stopping doorbells, stopping interrupts, stopping device consumption, draining GPU access, draining CPU access, draining scanout access, invalidating mappings and releasing or recycling the memory. A hook returning false means that exact step is not definitely complete and may be polled again; true is latched by the sequencer and that hook is never repeated. `complete` exists only after memory release succeeds, so early completion cannot authorize reuse. The hooks, not the portable sequencer, own the platform mechanism and must bind it to the exact queue generation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 29.4 requires stop, drain, invalidation and only-then-release ordering, while MosaicDisplay adds scanout references, but neither defines the platform operations or an ordering among the three stop steps or among GPU/CPU/scanout drain. A fixed order is fail-closed and testable: stopping new notification/consumption edges before drain prevents the teardown from depending on activity it is trying to retire, and memory release remains the sole terminal step. Generic `inout` hooks avoid stored closure allocation in Embedded Swift while still allowing asynchronous hardware evidence to be polled without pretending that a request is completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1297, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
