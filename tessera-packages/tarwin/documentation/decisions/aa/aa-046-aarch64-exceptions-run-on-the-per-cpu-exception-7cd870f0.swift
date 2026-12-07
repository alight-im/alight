import DocKit

/// DocKit conversion of `AA-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-046 — aarch64 exceptions run on the per-CPU exception stack and leave it for work that must…", path: "tarwin/decisions/aa/aa-046-aarch64-exceptions-run-on-the-per-cpu-exception-7cd870f0")
enum DecisionAA046Aarch64ExceptionsRunOnThePer7CD870F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 exceptions run on the per-CPU exception stack and leave it for work that must sleep or switch threads. The control block at TPIDR_EL1 gains two words: a thread-work request at offset 40 and the kernel stack top of the thread the CPU runs at offset 48 (56 bytes in all). When the outermost exception of a CPU returns with the request set, the exit path copies the 848-byte frame to the interrupted thread's own kernel stack (below the interrupted stack pointer for kernel code, at the published top for user code) and calls the composition's `tarwin_aarch64_thread_work(frame, slot)` there with interrupts masked; the frame is restored from where it now is. Kernel code interrupted with IRQs masked (SPSR.I) and EL2 code on SP_EL0 never get thread work; the request stays set. PSTATE.I is all the exit path knows: a thread that disabled preemption through a preemption count or the GIC priority mask can still take a synchronous exception or a pseudo-NMI, so the thread-work function checks that state and returns without sleeping, and the code that re-enables preemption runs the deferred work. The dispatcher sets the request with `armRequestThreadWork`, the thread-work function takes it with `armTakeThreadWork`, and the scheduler publishes the stack top with `armPublishThreadStackTop` at every switch. A thread's stack budget therefore includes one 848-byte frame plus the thread-work path below its deepest preemptible point.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 puts interrupts and exceptions on per-CPU stacks and section 12.9 makes the kernel fully preemptible, but a frame on a per-CPU stack is overwritten by the CPU's next first-level entry, so nothing could sleep in a system call or be preempted by an interrupt. The spec does not say how the two meet. Moving the frame only when work is requested keeps interrupt handling on the per-CPU stack as written and costs nothing on exits without work; a per-CPU request word, rather than the dispatcher's return value, lets a nested handler make the request. `tests/PreemptionProbe/run.sh` runs it on QEMU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2371, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
