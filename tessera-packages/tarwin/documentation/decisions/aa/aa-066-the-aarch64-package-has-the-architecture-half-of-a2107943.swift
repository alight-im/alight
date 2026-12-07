import DocKit

/// DocKit conversion of `AA-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-066 — The aarch64 package has the architecture half of kernel debugging (section 28.5) as…", path: "tarwin/decisions/aa/aa-066-the-aarch64-package-has-the-architecture-half-of-a2107943")
enum DecisionAA066TheAarch64PackageHasTheArchitectureA2107943 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 package has the architecture half of kernel debugging (section 28.5) as self-hosted debug in `KernelDebug.swift`. The kernel runs at EL2 with `HCR_EL2.TGE` set, so its own debug exceptions come to its own vectors, and only while `MDSCR_EL1.KDE` is set and `PSTATE.D` is clear. `ArmDebugMonitorControl(stepping:matching:)` is the `MDSCR_EL1` value: `SS` for a step, `MDE` when anything is programmed, `KDE` with either, and `TDCC` always, so EL0 cannot use the debug communication channel. `ArmKernelBreakpoint` and `ArmKernelWatchpoint` encode matches for EL2 only (`HMC` one, `SSC` 0b11, privilege field zero); a watchpoint is bytes of one doubleword (`BAS`) or a naturally aligned power-of-two block of 16 bytes to 2 GiB (`MASK`), and a range that is neither is refused, not widened. `ArmKernelDebugSet` holds one session's breakpoints and watchpoints as register values within the counts `ID_AA64DFR0_EL1` reports; every CPU programs the same set with `ArmKernelDebugUnit.apply(_:stepping:)`, and the step request is per CPU. `ArmKernelDebugUnit.reset()` disables every breakpoint and watchpoint, idles the monitor and clears the OS lock and OS double lock; every CPU calls it at bring-up and after a resume from a power-down state, in every image. `armKernelDebugTrap(slot:syndrome:)` classifies a synchronous exception from the kernel as a `BRK`, a completed step, a breakpoint or a watchpoint, as a function beside `armExceptionDisposition`, whose answer for the same exceptions stays `kernelPanic`. `ArmTrapFrame` gains debugger writes for a stopped frame: any of x0 to x30, a 16-byte-aligned stack pointer, a 4-byte-aligned program counter, and of the program state only NZCV, `SS` and (for a frame that interrupted the kernel) DAIF; a value that differs anywhere else is refused. The registers are reached through new assembly accessors; the indexed ones are compare chains over the sixteen encodings with no indirect branch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 gives the debug image a stub that stops, steps and resumes the kernel, and the debug image's stepping (`tarwin-trace/debug-image`) says the aarch64 composition sets `MDSCR_EL1.SS` and `KDE`; the spec does not say how the architecture provides that. Hardware step is used because it needs no instruction decoding and no patching of kernel text, which is mapped read-only. EL2-only matching keeps a kernel breakpoint from stopping user code at an equal address. Refusing an inexpressible watch range keeps the debugger from being told about accesses it did not ask about; it can split the range. The classification is a separate function so a release image, which has no stub, keeps treating a kernel debug exception as the fault it is, and so existing switches over the disposition are unchanged. Limiting program-state writes keeps a debugger from resuming a kernel frame at another exception level or without a protection the kernel had set. Resetting in every image gives the registers a defined state, which reset does not, and the reset values of the OS lock would otherwise suppress the exceptions the debug image relies on.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2632, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
