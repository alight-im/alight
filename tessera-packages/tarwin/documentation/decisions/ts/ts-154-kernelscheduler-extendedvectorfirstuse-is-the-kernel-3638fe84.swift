import DocKit

/// DocKit conversion of `TS-154` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-154 — KernelScheduler.extendedVectorFirstUse is the kernel scheduler's one trap entry for section 12.10 rule 3.", path: "tarwin/decisions/ts/ts-154-kernelscheduler-extendedvectorfirstuse-is-the-kernel-3638fe84")
enum DecisionTS154KernelschedulerExtendedvectorfirstuseIsTheKernel3638FE84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelScheduler.extendedVectorFirstUse` is the kernel scheduler's one trap entry for section 12.10 rule 3. The architecture decodes the unit and the architectural thread whose user instruction trapped and calls it in whatever interrupt state the exception arrived with; the operation uses `enter`, so a reschedule already sent to that processor is caught up before the machine hook runs, and takes no scheduling action after the mask change because a used unit does not change precedence. The result is the `SchedulerHeart` trap answer unchanged: enabled, already enabled, refused, or not running.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The lazy-unit mask and the machine's hardware enable have to be one atomic decision, but the trap arrives outside the scheduler and another processor may already have changed this one's run queue. Entering through the same catch-up rule as every thread operation keeps the machine from enabling a unit for a thread the run queue no longer has running. The mask itself does not alter eligibility or priority, so no redispatch follows it; making the trap entry look like a scheduling operation would only lengthen a section 12.9 window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2491, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
