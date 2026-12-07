import DocKit

/// DocKit conversion of `TS-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-150 — TarwinSchedKernel is the scheduler half of the WorkInterval object boundary…", path: "tarwin/decisions/ts/ts-150-tarwinschedkernel-is-the-scheduler-half-of-the-a7c83994")
enum DecisionTS150TarwinschedkernelIsTheSchedulerHalfOfA7C83994 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinSchedKernel` is the scheduler half of the WorkInterval object boundary: `applyWorkIntervalBoostsLocked` applies one interval's current boost decision to every validated resident member through the SMP coordinator and tells each affected processor; `clearWorkIntervalBoostLocked` clears the independent boost of a member that left; and `remove` reports the exit through `KernelSchedulerPlatform.workIntervalThreadExited` under the scheduler lock. The locked hooks never switch a thread because the interval can still be borrowed inside the object operation; the unlocked operations, or the composition's scheduler-lock wrapper, settle the caller's processor after that operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.4 requires the scheduler to boost a group when its interval is about to miss, and EX-188 puts the object's membership and history under the scheduler lock. The hooks have to mutate run queues without re-entering the object or switching while it is borrowed: a context switch there could let another caller observe the object's intentionally empty in-flight state. Validation before mutation keeps an unknown or exited member from leaving a half-applied boost, while the exit notification keeps membership exact even when a thread ends without leaving explicitly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2487, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
