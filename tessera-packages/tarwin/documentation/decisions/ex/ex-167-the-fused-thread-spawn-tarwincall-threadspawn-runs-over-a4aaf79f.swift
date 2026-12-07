import DocKit

/// DocKit conversion of `EX-167` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-167 — The fused Thread.spawn (TarwinCall.threadSpawn) runs over the native call context…", path: "tarwin/decisions/ex/ex-167-the-fused-thread-spawn-tarwincall-threadspawn-runs-over-a4aaf79f")
enum DecisionEX167TheFusedThreadSpawnTarwincallThreadspawnA4AAF79F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The fused `Thread.spawn` (`TarwinCall.threadSpawn`) runs over the native call context: `KernelTaskContext` conforms to `ThreadSpawnContext` over a `ThreadSpawnMachine` (`providers/Sources/TarwinCallKernel/ThreadSpawn.swift`). The kernel reserves one region per thread, from the bottom an unmapped guard, the stack and one page for the thread control block, the last two zero-filled, mapped read and write and charged to the process. `stackSize` 0 is `ThreadSpawnMachine.defaultStackBytes` (what `System.info(.Limits)` reports); sizes round up to pages; the guard is the larger of the rounded `guardSize` and 64 KiB; sizes that cannot be rounded or do not fit the user range are `InvalidArgument` before anything is made. The region is the thread's as its shadow stack is: the machine releases it when the thread has stopped, and the call releases it (`releaseThreadRegion`) on every path that does not create the thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 7.1 and 7.3 say the kernel builds the stack from the options and leave the layout open; section 11.3 rule 1 fixes the guard's minimum and the control block's presence, and the hosted kernel's `ThreadSpawnLayout` already lays the three out in this order. A thread spawned this way uses no TLS (LT-013), so the control block is one zeroed page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 957, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
