import DocKit

/// DocKit conversion of `AC-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-031 — The guest's Scheduling cases give each run queue a clock the case advances and a…", path: "tarwin/decisions/ac/ac-031-the-guest-s-scheduling-cases-give-each-run-13a51fbd")
enum DecisionAC031TheGuestSSchedulingCasesGive13A51FBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's Scheduling cases give each run queue a clock the case advances and a recording machine boundary, and dispatch only at the instants the run queue names as its next timer event. They assert orderings, shares and the §12.2 and §12.3 bounds, with a starvation wait allowed to exceed its bound by the quanta of the threads dispatched ahead at that instant; they have no case for `sched.preemption-critical-section` or the §12.11 targets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No kernel image with threads and a timer interrupt boots under the suite executor yet, so wall-clock latency cannot be measured on target; the scheduler's decisions can be, on each instruction set. A simulated clock makes those decisions exact and repeatable, and a latency key without a real measurement must stay NOT VERIFIED (AC-026).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2235, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
