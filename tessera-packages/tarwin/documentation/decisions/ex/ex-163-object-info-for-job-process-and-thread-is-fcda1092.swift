import DocKit

/// DocKit conversion of `EX-163` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-163 — Object.info for Job, Process and Thread is the task space's…", path: "tarwin/decisions/ex/ex-163-object-info-for-job-process-and-thread-is-fcda1092")
enum DecisionEX163ObjectInfoForJobProcessAndFCDA1092 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Object.info` for `Job`, `Process` and `Thread` is the task space's: `KernelTaskSpace.objectInfo(_:version:address:bytesAvailable:caller:machine:)` writes version 1 of `JobInfo`, `ProcessInfo` or `ThreadInfo` (`ObjectInfoWire`) and answers nil for any other object, so a `CallMachine.objectInfo` starts with it. Any other version is `NotSupported`; a buffer shorter than the record is `BufferTooSmall` with the record's size and writes nothing. The record is one snapshot, built in kernel scratch under the process's lock (the job-tree lock for a job) and copied to the caller after the lock is released. The figures other packages keep come through `TaskUsageMachine`, read before any lock: a process's start time (Boottime), CPU time, resident and mapped bytes, and the CPU time of a thread and of a job's subtree. `appId` and `isMain` are the identity `Process.create` recorded. A job's `residentBytes` is the footprint charged beneath it, which the memory package reports with `KernelTaskSpace.setFootprint(of:to:)`; a charge that would pass the memory limit of the job or an ancestor is refused. A thread's record is read under the caller's process lock, so a thread handle that names a thread of another process is `NotSupported`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 7.2 and 11.2 define the records and leave their production to the object's section; sections 9 and 11 do not say which lock makes a record consistent or where the scheduler's and memory package's figures enter. A thread handle carries no `Transfer` (11.3), so no caller can hold another process's thread; the refusal keeps the lock order (no process's lock under another's) if a composition ever installs one. Section 11.1's memory limit needs the footprint in the tree, and 11.5 has the job's accounting updated at termination, which `detach` already does.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 953, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
