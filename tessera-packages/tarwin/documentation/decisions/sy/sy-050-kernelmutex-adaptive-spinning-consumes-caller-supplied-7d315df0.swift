import DocKit

/// DocKit conversion of `SY-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-050 — KernelMutex adaptive spinning consumes caller-supplied paravirtual owner evidence…", path: "tarwin/decisions/sy/sy-050-kernelmutex-adaptive-spinning-consumes-caller-supplied-7d315df0")
enum DecisionSY050KernelmutexAdaptiveSpinningConsumesCallerSupplied7D315DF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelMutex` adaptive spinning consumes caller-supplied paravirtual owner evidence through non-escaping closure entry points (`lockParavirtual`, `lockParavirtualYield` and their interrupt forms), so guest scheduler/architecture state can be captured without kernel allocation. A composition that has proven steal time maps the current owner thread to `MutexParavirtualOwnerEvidence` (virtual CPU plus preempted bit); consistent preemption ends spinning immediately, and when directed yield is available the acquisition issues at most one yield before rechecking the owner word. A release during that hypercall is acquired normally, a still-preempted owner enters the ordinary sleeping queue, and missing or negative evidence is exactly the architectural bounded spin. The interrupt-safe form keeps probe and hypercall before the interrupt mask because neither belongs in the gate critical section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.7 requires paravirtual spin and yield hints while section 15.1 requires mutex adaptive spinning. Without this boundary a Tarwin guest could prove a lock owner's virtual CPU was host-preempted and still burn its own virtual CPU for the whole spin budget, or repeat unbounded hypercalls without a release recheck. One bounded yield is enough because yield is only a hint: correctness and final waiting remain the mutex's FIFO sleeping queue, while the owner-word recheck preserves acquisition linearization. Tests: `ParavirtualMutexTests` exact yield/queue, no-yield, fallback, release-recheck and interrupt-order cases; benchmark: `testPreemptedOwnerAdmissionBenchmarkAtScale`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 55, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
