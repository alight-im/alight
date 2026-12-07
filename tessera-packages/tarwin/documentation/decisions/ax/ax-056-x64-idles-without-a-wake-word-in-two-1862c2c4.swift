import DocKit

/// DocKit conversion of `AX-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-056 — x64 idles without a wake word in two more ways (sections 12.7 and 26.1…", path: "tarwin/decisions/ax/ax-056-x64-idles-without-a-wake-word-in-two-1862c2c4")
enum DecisionAX056X64IdlesWithoutAWakeWord1862C2C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 idles without a wake word in two more ways (sections 12.7 and 26.1; `IdleWait.swift`), for the CPUs and states MONITOR and MWAIT (AX-053) do not serve. `x64HaltWait(clearBuffers:)` over `tarwin_x64_halt_wait` is C1 on every CPU: the caller has interrupts masked and has decided there is nothing to run; STI is the instruction directly before HLT, so an interrupt pending at the call or arriving at any point after the caller's decision ends the halt, its handler runs inside the call, and CLI is the instruction after. `x64PortWait(_:clearBuffers:)` over `tarwin_x64_port_wait` enters an ACPI state whose register is a system I/O port (`X64PortIdleState`: a `_CST` SystemIO entry, or the FADT's P_LVL2 and P_LVL3) by a byte read of that port with interrupts masked throughout, so the interrupt that ends the state stays pending for the caller; where the platform has the ACPI power-management timer in I/O space a 32-bit read of it follows (`settlePort`), the customary delay for chipsets that stop the CPU a few instructions after the read. A state with port 0, a settle port that overlaps the state's port, or one whose four bytes run past the last port is not constructible. Both calls are refused, executing nothing, with interrupts unmasked; `clearBuffers` executes VERW as the last thing before the wait (section 25.8). Neither watches memory: whoever makes work for a CPU idling this way sends it an IPI. System I/O ports themselves are `x64PortRead8/16/32` and `x64PortWrite8/16/32` (`PortIO.swift`); an access that would run past port 0xFFFF is not made (`x64PortAccessValid`). Two changes to the exception path carry this. First, an NMI, machine check or debug trap can be delivered exactly on a HLT or MWAIT that follows STI, where the interrupt the wait was to see may already have been taken by the time the handler returns to the wait, which would then sleep with nothing to end it; `tarwin_x64_exception_common` therefore saves, for a frame whose RIP is the HLT of the halt wait or the MWAIT of the interrupt-taking monitor wait, the address of the instruction after it, so the wait ends early, which every caller already allows. Second, returning to a kernel RIP other than the interrupted one (this, and the user-copy fixups a composition applies by storing `X64TrapLayout.rip`) faults with #CP under a supervisor shadow stack, since IRET compares the return address with the copy the delivery pushed there; the exit therefore, for a kernel-origin frame with a shadow stack active (RDSSP nonzero), compares the frame's RIP with that copy and rewrites it with WRSS when they differ (`X64SupervisorCET.tarwinKernel` enables WRSS). `tests/IdleWaitProbe/run.sh` runs it on one QEMU CPU with the local APIC timer as the wake source and the package's exception path taking the interrupt: port reads and writes of each width against the serial scratch register, the firmware configuration device and the PCI configuration address register; the refusals; halts the timer ends, with and without VERW; a halt entered with the interrupt pending; a single-stepped halt wait with nothing armed, whose debug trap lands on the HLT and which returns only because the entry resumes past it (and the same for MWAIT on a CPU model that has MONITOR); the port wait's contract; each wait with the callee-saved registers checked. Not executed anywhere: a port read that actually stops a CPU (QEMU has no processor idle port; the read there returns at once), and the shadow-stack rewrite (no QEMU through 11.1 emulates CET shadow stacks and this machine's CPU has none); `tests/check-entry-assembly.sh` checks that the instructions are in the exit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names idle states but not the x64 entry, and section 5.1's x64 row does not require MONITOR and MWAIT, so a CPU without them needs an idle that cannot lose a wake: STI directly before HLT is the documented way to unmask and halt in one step. Port-read states are what `_CST` gives on AMD and older Intel platforms; interrupts stay masked across the read because the chipset wakes on a pending interrupt regardless and the idle loop then accounts the residency before a handler runs. Fixing the trap-on-wait window at the exception entry covers every vector at once and costs two compares; rewriting the shadow copy at the exit is the only place that sees every kernel frame whose RIP moved.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2642, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
