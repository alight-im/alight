import DocKit

/// DocKit conversion of `EX-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-136 — The native kernel's jobs and processes are KernelTaskSpace in TarwinCallKernel: the job…", path: "tarwin/decisions/ex/ex-136-the-native-kernel-s-jobs-and-processes-are-a7a16771")
enum DecisionEX136TheNativeKernelSJobsAndA7A16771 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's jobs and processes are `KernelTaskSpace` in `TarwinCallKernel`: the job tree, pooled job and process objects in caller-pinned slabs, and one `ProcessCallState` per process that owns its `ProcessExecution`, whose handle table is the process's only handle namespace. `KernelTaskContext` conforms to `JobControlContext`, `ProcessControlContext`, `CurrentProcessContext`, `CurrentThreadContext`, `ExitingProcessContext` and `ThreadExitContext`. Locks are taken in one order: a process's lock (lifecycle and handle table), then the job-tree lock, then the object space's locks. No process lock is taken under the tree lock or under another process's lock, and no object reference is dropped under the tree lock. A job object is kept by its handles, by each child job and by each member process, so it leaves the tree only when empty; the root job is the kernel's. A process object is kept by its handles and by one kernel reference that ends when cleanup has finished. Termination is one path, `settle`: the handle table is drained under the process lock without the tree lock, then the process is detached and `TERMINATED` published under the tree lock, then the references go. A tightened handle limit reaches a running process at its next table write, through a policy generation each process compares. Process storage (thread slots, handle cells) is handed in at creation and handed back by `takeReleased` after the read epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.1 and 11.5 give the rules but not the lock order, object lifetimes or storage ownership. A handle close already holds the process lock when it needs the tree (kill-on-close, job destruction), and a job call needs the tree and the caller's table, so process-then-tree is the only order both can take; draining the table outside the tree lock keeps a closing job from re-entering it. References from children and members make the tree's "remove only an empty job" rule hold by construction, with no scan at destruction. A generation compare costs one load per table write, where walking every process of a job subtree at `Job.setPolicy` would cost the subtree under the tree lock.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 926, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
