import DocKit

/// DocKit conversion of `AA-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-063 — The aarch64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10…", path: "tarwin/decisions/aa/aa-063-the-aarch64-half-of-the-kernel-floating-point-a7419e4c")
enum DecisionAA063TheAarch64HalfOfTheKernelA7419E4C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The aarch64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10 rule 2) is `ArmKernelFloatingPointLane` (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelFloatingPoint.swift`): two words naming one CPU's nesting frames, `frames` consecutive 528-byte, 16-byte-aligned blocks of pinned memory the composing kernel gives each CPU (at least `SchedulerHeart.maximumKernelFloatingPointDepth` of them). A `SchedulerMachine` forwards `saveUserFPForKernel(thread:depth:)` to `enter(depth:)` and `restoreUserFPForKernel(thread:depth:)` to `leave(depth:)`. The lane holds an address rather than the frames themselves so that it is two plain words whose zero pattern has no frame and refuses every bracket; it can therefore be a kcore per-CPU variable, which a CPU's block zero-fills, without the block having to carry 16-byte-aligned vector storage. `enter` copies q0 to q31, FPCR and FPSR into frame `depth` with the architected exceptions masked and then writes zero to FPCR and FPSR (`tarwin_aarch64_fp_kernel_defaults`): the spec says the saved state must come back and kernel state must not leak, and is silent on the control state kernel vector code runs under; inheriting the interrupted code's rounding mode, flush-to-zero or trapped exceptions would make kernel results depend on the user thread, so kernel code starts from the reset meaning (round to nearest, no trap, no cumulative flag) and sets anything else itself. `leave` puts frame `depth` back and by that overwrites every register the kernel code used, which is what keeps kernel state out of the user frame. The zeroing is an assembly routine listed in `floating-point.symbols`, not Swift, because the kernel image gate (AA-061) admits FPCR and FPSR only in listed routines. The exception entry already saves and restores the vector state of whatever it interrupts, so a handler's bracket cannot disturb the bracket it interrupted even before its own `enter`; the frames serve brackets nested by call and the scheduler's contract. `tests/KernelFloatingPointProbe/run.sh` executes it on QEMU: kernel vector code in a level-0 bracket interrupted by timer handlers that open level-1 brackets, brackets nested by call to level 2, refused levels, and the user's registers, FPCR and FPSR compared bit for bit at the end.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2629, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
