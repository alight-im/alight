import DocKit

/// DocKit conversion of `TS-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-118 — Preemption-off windows (section 12.9) are measured by PreemptionAccountedMask…", path: "tarwin/decisions/ts/ts-118-preemption-off-windows-section-12-9-are-measured-d1a150a7")
enum DecisionTS118PreemptionOffWindowsSection129D1A150A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Preemption-off windows (section 12.9) are measured by `PreemptionAccountedMask` (`tarwin-sched/Sources/TarwinSched/PreemptionBudget.swift`), which wraps the architecture's interrupt mask and is itself an interrupt mask, so kcore's interrupt-masking spin locks instantiated over it report every hold to the processor's `PreemptionBudgetMonitor` without the lock knowing. Nested locks and per-CPU sections are one window from the outermost entry to the matching exit; the clock is read only at those two points. Each closed window is handed to the composition as a `PreemptionWindow` (kind, entry, exit, status), which is the record a trace event carries. The scheduler names its own `PreemptionMaskSource` protocol with the same two requirements as kcore's `KernelInterruptMask`, and does not import kcore; a composition states the conformance in one line. No `SchedulerEvent` case is added.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 requires the bound to be checked by tracing but names no mechanism. Measuring at the mask is the one place every spin lock and per-CPU section already passes through, so no lock can forget it. The scheduler module is compiled by many package gates with only the time module beside it, so a kcore import would break them; the mirrored protocol costs one line at composition and is proven against kcore's real locks in the package tests. `SchedulerEvent` is switched over exhaustively by other packages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1628, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
