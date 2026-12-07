import DocKit

/// DocKit conversion of `AR-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-067 — The rv64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10 rule…", path: "tarwin/decisions/ar/ar-067-the-rv64-half-of-the-kernel-floating-point-cdf2cee4")
enum DecisionAR067TheRv64HalfOfTheKernelCDF2CEE4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The rv64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10 rule 2) is `Rv64KernelFloatingPointLane` (`tarwin-arch-rv64/Sources/TarwinArchRv64/KernelFloatingPoint.swift`), the counterpart of AA-063: the address of one hart's nesting frames, their count and the hart's `vlenb`, in pinned 64-byte-aligned memory the composing kernel gives each hart (at least `SchedulerHeart.maximumKernelFloatingPointDepth` frames of `frameBytes(vlenb:)` bytes, 320 plus thirty-two registers rounded up to 64). A `SchedulerMachine` forwards `saveUserFPForKernel(thread:depth:)` to `enter(depth:)` and `restoreUserFPForKernel(thread:depth:)` to `leave(depth:)`; the zero pattern of the lane has no frame and refuses every bracket, so it can be a kcore per-CPU variable. `enter` copies f0 to f31, fcsr, v0 to v31, vtype, vl, vstart and vcsr into frame `depth` with interrupts off and then writes zero to fcsr, vcsr and vstart (`tarwin_rv64_fp_kernel_defaults`, listed in `floating-point.symbols` for the image gate of AR-066): the spec is silent on the control state kernel floating-point code runs under, and inheriting the interrupted code's rounding modes or a nonzero vstart would make kernel results depend on the user thread. vl and vtype are left as found, because vector code sets both before its first operation and there is no neutral value to give them short of the illegal type. `leave` puts the frame back and by that overwrites every register the kernel code used. Unlike aarch64 and x64 the trap entry saves no vector register of what it interrupts (f0 to f31 and fcsr only), so on rv64 the handler's frame is the only thing that keeps the interrupted code's v0 to v31 and vector control state: a handler must open its bracket before its first vector instruction, which is what section 12.10 rule 2 already requires. The save routine stops the hart rather than write when the hart's `vlenb` is not the lane's. `tests/KernelFloatingPointProbe/run.sh` executes it on QEMU: kernel floating-point code in a level-0 bracket interrupted by timer handlers that open level-1 brackets and replace every f and v register, vl, fcsr and vcsr, brackets nested by call to level 2, refused levels, and the user's registers and control state compared at the end. The available emulator has no vector extension, so the vector instructions (whole-register loads and stores, `vsetvl` and the vector CSRs, the forms the port's own routines use) are performed by the preemption probe's machine-mode firmware against a 128-bit register file; the floating-point half runs natively.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2692, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
