import DocKit

/// DocKit conversion of `GP-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-051 — The fence-signal trace event (section 28.2) leaves the fence pool through…", path: "tarwin/decisions/gp/gp-051-the-fence-signal-trace-event-section-28-2-43fca95b")
enum DecisionGP051TheFenceSignalTraceEventSection43FCA95B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The fence-signal trace event (section 28.2) leaves the fence pool through `FenceMachine.signaled(fence:value:)` (`tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift`), which `KernelFences` calls once for each `Fence.signal` that advanced a timeline, with the fence's KOID and the value, after the fence's lock is released and still inside `critical` on the signalling CPU. A signal that advanced nothing (a value at or behind the timeline, a revoked fence, a handle without `Signal`, a handle that is no fence) and every `Fence.wait` report nothing. In the native kernel the adapter passes it to `FenceCallMachine.fenceSignaled(fence:value:)` (`tarwin-gpu/gpu-kernel`), which the composition answers with `KernelObserver.fenceSignal(cpu:fence:status:)` of `tarwin-trace/observe` (OB-060). The requirement has no default, so a composition cannot leave the event out by omission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 lists fence signals among the kernel trace events. The call provider knows only the handle name, and the trace adapter of OB-060 needs the fence's KOID and the outcome, which exist only inside the pool; `tarwin-trace/observe` depends on tarwin-gpu, so the pool cannot call the observer and reports through its machine instead. Reporting outside the fence's lock keeps a trace ring write out of the section that wakes waiters; staying inside `critical` keeps the record on the ring of the CPU that signalled.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2532, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
