import DocKit

/// DocKit conversion of `AX-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-049 — x64 exceptions run on the per-CPU exception stack and leave it for work that must sleep…", path: "tarwin/decisions/ax/ax-049-x64-exceptions-run-on-the-per-cpu-exception-24268a14")
enum DecisionAX049X64ExceptionsRunOnThePer24268A14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 exceptions run on the per-CPU exception stack and leave it for work that must sleep or switch threads, as aarch64 does (AA-046). The control block at GS base gains two words: a thread-work request at offset 56 and the kernel stack top of the thread the CPU runs at offset 64 (72 bytes in all). When the outermost exception of a CPU returns with the request set, the exit path copies the 1408-byte frame to the interrupted thread's own kernel stack (below the interrupted RSP for kernel code, at the published top for user code) and calls the composition's `tarwin_x64_thread_work(frame, vector)` there with interrupts off; the frame is restored from where it now is. Kernel code interrupted with RFLAGS.IF clear never gets thread work; the request stays set. The dispatcher sets the request with `x64RequestThreadWork`, the thread-work function takes it with `x64TakeThreadWork`, and the scheduler calls `x64PublishThreadStack` at every switch. That call writes the thread's kernel stack top to three places: the control block word, TSS.RSP0 and the SYSCALL stack top. An entry from user code therefore lands on the thread's kernel stack, never on the exception stack: the entry path keeps its saved words on the landing stack while it builds the frame on the exception stack, so the two must differ. With supervisor shadow stacks on, the same call writes the thread's shadow-stack token address to IA32_PL0_SSP; an interrupt gate without IST loads it by itself, and `tarwin_x64_syscall_entry` runs SETSSBSY before its first CALL, because SYSCALL leaves SSP zero. `tarwin_x64_iret_frame` writes IA32_PL3_SSP only when shadow stacks are on, since the register does not exist otherwise. `X64InterruptFlagMask` is the `KernelInterruptMask` of x64: it saves RFLAGS and clears IF.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8.3 and 12.9 meet on x64 as they do on aarch64, and the spec does not say how. Publishing one stack top for RSP0, SYSCALL and thread work keeps a single fact per thread. `tests/PreemptionProbe/run.sh` preempts kernel and user threads from the local APIC timer and sleeps in a system call on QEMU; the host has no CET, so the SETSSBSY and IA32_PL0_SSP paths are assembled but not run.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2397, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
