import DocKit

/// DocKit conversion of `GP-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-029 — GPU timeline completion ordering is a fixed direct-indexed sequence ring owned by one queue generation.", path: "tarwin/decisions/gp/gp-029-gpu-timeline-completion-ordering-is-a-fixed-direct-3f4147f8")
enum DecisionGP029GpuTimelineCompletionOrderingIsA3F4147F8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        GPU timeline completion ordering is a fixed direct-indexed sequence ring owned by one queue generation. Admission itself issues the nonzero monotonically increasing sequence; nonzero exported signal values are strictly increasing, while zero means the item carries no fence signal but still orders later work; full windows, regression and sequence exhaustion refuse work rather than wrapping or reusing authority. Completion evidence names an exact live sequence. In exact-execution mode out-of-order evidence is device/transport corruption; in uncertain mode valid later evidence remains in its fixed slot until all earlier submissions are terminal. Duplicate, stale, future or order-violating evidence faults the lane without mutation, while reset still drains every outstanding record exactly once in submission order, preserves evidence already known finished, fails uncertain work and retires the generation. The sequencer publishes ordered finished/failed events to the driver callback but never signals a fence or turns failure into success itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 29.5 requires exact execution-order completion where hardware exposes it, completion only after the earliest uncertain work otherwise, and terminal completion or failure during reset, but does not define the driver representation. Serial queues already have monotonic sequence identity, so direct modulo indexing gives constant-time admission/evidence lookup without scans or allocation; retaining only outstanding terminal bits, not history, keeps cost independent of completed-frame count. Latching noncanonical evidence as a lane fault follows the same fail-closed transport rule as user-mode rings, while keeping reset draining available prevents the fault itself from leaving fence waiters indeterminate. Separating ordered evidence from the actual fence transition preserves the family-specific meaning of failure and avoids claiming that a later successful operation proves earlier uncertain work finished.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1302, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
