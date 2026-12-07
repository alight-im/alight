import DocKit

/// DocKit conversion of `GP-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-019 — Paravirtual software-lane diagnostics are fixed, context-isolated state.", path: "tarwin/decisions/gp/gp-019-paravirtual-software-lane-diagnostics-are-fixed-context-6003aba8")
enum DecisionGP019ParavirtualSoftwareLaneDiagnosticsAreFixed6003ABA8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paravirtual software-lane diagnostics are fixed, context-isolated state. A fault report carries the narrowest lane scope plus adapter, context where known, queue where known, kind, address class and recovery possibility, with no command bytes, pixel bytes, host pointers or memory contents. The lane state machine has fixed space for the initial command/transport fault and a second transport fault while publishing that failure. Counters are saturating submissions, published completions, faults, a current memory-pressure gauge, resets, power transitions and aggregate/maximum presentation latency; the trusted driver boundary may expose them to a client only after evaluating that client's live performance-entitlement query, and they are destroyed with the lane context rather than reset for reuse by another client.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 6, 17 and 29.6 require observability, honest fault scope and counter isolation without specifying a wire schema or portable representation. A context-bound lane can attribute these counters exactly, so no adapter-wide counter is allowed to masquerade as context evidence. Fixed two-report storage matches the lane's terminal state machine without allocation or unbounded history; aggregate plus maximum latency answers performance evidence without retaining per-frame client data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1292, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
