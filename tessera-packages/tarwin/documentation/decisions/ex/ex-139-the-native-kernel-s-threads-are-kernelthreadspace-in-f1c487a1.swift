import DocKit

/// DocKit conversion of `EX-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-139 — The native kernel's threads are KernelThreadSpace in TarwinCallKernel: pooled thread…", path: "tarwin/decisions/ex/ex-139-the-native-kernel-s-threads-are-kernelthreadspace-in-f1c487a1")
enum DecisionEX139TheNativeKernelSThreadsAreF1C487A1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's threads are `KernelThreadSpace` in `TarwinCallKernel`: pooled thread objects with their `ThreadExecution` in caller-pinned slabs, bound to the task space with `bind(threads:)`, recycled through the read epoch. `KernelTaskContext` conforms to `ThreadCreationContext` and `ThreadManagementContext`. `Thread.create` mints the object, has `CallMachine.prepareThread` prove the stack, guard and control block and make the shadow stack, kernel stack and context with no lock held, then under the process and tree locks admits the thread and installs its handle; a thread refused after preparation is handed to `discardThread`. A thread handle never carries `Transfer`, so a thread call resolves the handle in the caller's table and looks the thread up in the caller's own process. A full handle table is `QuotaExceeded`; an exhausted thread pool or thread-slot storage is `OutOfMemory`; an exiting process is `BadState`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 gives the inputs and what the kernel allocates but not where thread objects live or the order of the steps. Preparing outside the locks lets the memory package sleep while it allocates; admitting and publishing under one lock hold makes creation atomic to every other call. Destroying a thread object takes no tree lock, because the last reference to one can go under it when a thread stops.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 929, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
