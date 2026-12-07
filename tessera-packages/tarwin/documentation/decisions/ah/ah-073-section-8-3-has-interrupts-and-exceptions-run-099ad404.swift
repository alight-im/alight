import DocKit

/// DocKit conversion of `AH-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-073 — Section 8.3 has interrupts and exceptions run on per-CPU stacks of the thread stack's…", path: "tarwin/decisions/ah/ah-073-section-8-3-has-interrupts-and-exceptions-run-099ad404")
enum DecisionAH073Section83HasInterruptsAnd099AD404 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 8.3 has interrupts and exceptions run on per-CPU stacks of the thread stack's size, and the hardware ports leave those stacks for work that sleeps or switches threads (AA-046, AX-049, AR-053); nothing says what a hosted machine, whose contexts are host threads, does. A machine given exception stacks (`HostedMachine.installExceptionStacks`, `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ExceptionStacks.swift`; all CPUs offline, once) has one `HostedKernelStack` per CPU with a guard page below and, unless declined, a `HostedShadowStack` beside it. (1) The interrupt handler and the exception handler run on the stack of the CPU that takes the entry: the thread executing for the CPU moves its own stack pointer there (`hosted_call_on_stack` in the `CHostedStack` target, a dozen instructions for arm64 and x86-64; on another host the installation is refused), calls the handler and moves back, so it remains the same host thread and everything per-CPU and per-thread is answered as for the interrupted code. An entry taken while the CPU is on the stack nests on it. The CPU's exception shadow stack is the active one for the handler and the interrupted one afterwards. (2) `switchContext(to:)` is refused on the exception stack and counted: a context parked there would be overwritten by the CPU's next first-level entry. (3) A handler asks for thread work with `requestThreadWork()`, a per-CPU request a nested handler can make too. When the outermost entry of a CPU returns and what it interrupted is user code or kernel code that had ordinary interrupts unmasked, the exit path runs the function installed with `setThreadWorkHandler` on the interrupted thread's own stack with ordinary interrupts masked; it takes the request with `takeThreadWork()` and may switch contexts, and the thread may return from it on another CPU, whose mask is then the interrupted one. The function gets the trap frame when an exception was left and nil for an interrupt (the hosted machine delivers interrupts at delivery points and has no frame for them). Kernel code interrupted with interrupts masked, by a non-maskable interrupt or an exception, gets no thread work and the request stays set. (4) A machine without exception stacks behaves as before: handlers run where they interrupted, and `requestThreadWork()` is false.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hosted port had no per-CPU stack, so a kernel package's interrupt path ran on whatever stack it interrupted, its depth was charged to the wrong stack, and the thread-work rule of the hardware ports could not be exercised on the host. Moving the stack pointer rather than handing the CPU to a helper thread keeps a delivery at one thread and costs no handoff; a handler therefore must return, which is what the rule requires of it anyway. Installation is opt-in because existing host tests switch contexts inside handlers. `ExceptionStackTests` and the benchmark `testExceptionStackDeliveryDoesNotGrowWithCPUCount` cover it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2081, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
