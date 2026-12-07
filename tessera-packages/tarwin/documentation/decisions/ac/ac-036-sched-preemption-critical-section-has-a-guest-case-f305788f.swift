import DocKit

/// DocKit conversion of `AC-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-036 — sched.preemption-critical-section has a guest case (superseding that part of AC-031).", path: "tarwin/decisions/ac/ac-036-sched-preemption-critical-section-has-a-guest-case-f305788f")
enum DecisionAC036SchedPreemptionCriticalSectionHasAF305788F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `sched.preemption-critical-section` has a guest case (superseding that part of AC-031). It composes, per processor, a run queue and a timer queue behind kcore's interrupt-masking ticket locks over `PreemptionAccountedMask`, so the windows are the ones the kernel's tracing build would trace and `PreemptionBudgetMonitor` judges them. `check-preemption-guest.sh` runs it on one processor with QEMU's instruction counter as the clock, one nanosecond per instruction; `TARWIN_PREEMPTION_REAL_TIME=1` selects every processor on the host clock. The §12.11 targets still have no case.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 bounds wall time on a device, and its check is a trace in continuous integration. Under an emulator, wall time includes the host descheduling the virtual processor, which is not a property of the kernel; on this project's shared hosts that alone exceeds 20 microseconds. Instruction counting gives a repeatable measurement of what the kernel controls, the length of each path with preemption off, at a rate (one instruction per nanosecond) slower than any reference processor. It is a ceiling on path length, not device timing and not lock contention, and the README says so; the reference-device run of the same case remains the section 34 evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2240, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
