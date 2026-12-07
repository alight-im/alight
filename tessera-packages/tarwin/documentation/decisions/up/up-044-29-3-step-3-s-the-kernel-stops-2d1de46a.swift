import DocKit

/// DocKit conversion of `UP-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-044 — §29.3 step 3's \"the kernel stops every process\" is SoftRebootJobStop in the module…", path: "tarwin/decisions/up/up-044-29-3-step-3-s-the-kernel-stops-2d1de46a")
enum DecisionUP044293Step3SThe2D1DE46A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §29.3 step 3's "the kernel stops every process" is `SoftRebootJobStop` in the module `TarwinUpdateProcesses`, a `SoftRebootProcesses` (the protocol is in `TarwinUpdate`) over the kernel's job tree and thread stops (`tarwin-task`'s `JobTable` and `JobFreezeController`). A stop freezes the root job (§11.1's `Job.freeze`): every thread of every job stops at its next return to user space, a thread created afterwards stops at its first, and thawing a job below the root releases nothing while the root is frozen. Nothing is walked, so a stop costs the same with any number of jobs, processes and threads. A thread running user code on another CPU is stopped when that CPU enters the kernel, at the latest by the parking that follows in the sequence, so after `parkSecondaryCPUs` no user instruction runs. The stop comes after the device quiesce, as the spec orders them, which is also what lets the driver hosts answer the quiesce. `resumeProcesses(releaseStop:)` thaws the root and gives each stopped thread back to the scheduler, for a soft reboot that ended `fullRebootRequired` after the stop so that the system can shut down in order; a thread the scheduler did not take back is reported (`pending`) and released by asking again, and a root job that was frozen before the stop is left frozen (`heldByAnother`). A resume visits each job once. `stopped` is read from the job tree, not remembered, so a `Job.thaw` of the root by a thread still inside the kernel shows. Processes are not killed: the next kernel's memory map does not carry their memory, and a failed soft reboot needs them to shut down.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec says the kernel stops every process and not by what mechanism. §11.1 already defines stopping every thread of a job where it would next run user code and keeping it stopped; applied to the root job that is every process, with the kernel's own rule for new threads, and without a second mechanism to keep equal to it. Killing instead would cost a walk over every process inside the three-second interval and would leave nothing to shut down with when a later step fails.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2130, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
