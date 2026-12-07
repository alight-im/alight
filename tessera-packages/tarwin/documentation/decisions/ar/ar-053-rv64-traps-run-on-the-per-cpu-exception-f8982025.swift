import DocKit

/// DocKit conversion of `AR-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-053 — rv64 traps run on the per-CPU exception stack and leave it for work that must sleep or…", path: "tarwin/decisions/ar/ar-053-rv64-traps-run-on-the-per-cpu-exception-f8982025")
enum DecisionAR053Rv64TrapsRunOnThePerF8982025 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 traps run on the per-CPU exception stack and leave it for work that must sleep or switch threads, as aarch64 (AA-046) and x64 (AX-049) do. The control block at tp gains two words: a thread-work request at offset 72 and the kernel stack top of the thread the hart runs at offset 80 (88 bytes in all). The trap exit leaves the exception level first; when it was the outermost and the request is set, it copies the 560-byte frame to the interrupted thread's own kernel stack (below the interrupted sp for kernel code, at the published top for user code) and calls the composition's `tarwin_rv64_thread_work(frame)` there with interrupts off; the frame is restored from where it now is, and tp is read again after the call, since the thread may come back on another hart. Kernel code interrupted with sstatus.SIE clear (SPIE clear in the frame) never gets thread work; the request stays set. The dispatcher sets the request with `rv64RequestThreadWork`, the thread-work function takes it with `rv64TakeThreadWork`, and the scheduler calls `rv64PublishThreadStackTop` at every switch. A user entry needs no other per-thread word: it always lands on the exception stack, and the supervisor shadow-stack pointer it loads is the one the thread's last return to user mode saved, which the context switch carries. `Rv64InterruptEnableMask` is the `KernelInterruptMask` of rv64: it saves and clears sstatus.SIE.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8.3 and 12.9 meet on rv64 as on the other two architectures, and the spec does not say how. `tests/PreemptionProbe/run.sh` preempts kernel and user threads from the supervisor timer and sleeps in a system call on QEMU. The QEMU in use implements neither Zicfiss, the vector extension nor Sstc, so the probe runs under its own machine-mode firmware (`Monitor.S`, `Monitor.swift`), which performs exactly those instructions against a register file and carries stimecmp on the machine timer; shadow-stack checking itself is therefore not exercised.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2398, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
