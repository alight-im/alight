import DocKit

/// DocKit conversion of `AX-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-062 — The x64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10 rule…", path: "tarwin/decisions/ax/ax-062-the-x64-half-of-the-kernel-floating-point-0185263f")
enum DecisionAX062TheX64HalfOfTheKernel0185263F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The x64 half of the kernel floating-point bracket (sections 8.1 rule 2 and 12.10 rule 2) is `X64KernelFloatingPointLane` (`tarwin-arch-x64/Sources/TarwinArchX64/KernelFloatingPoint.swift`), the counterpart of AA-063: the address of one CPU's nesting frames, their count and an `X64KernelFloatingPointState`, in pinned 64-byte-aligned memory the composing kernel gives each CPU (at least `SchedulerHeart.maximumKernelFloatingPointDepth` frames). A `SchedulerMachine` forwards `saveUserFPForKernel(thread:depth:)` to `enter(depth:)` and `restoreUserFPForKernel(thread:depth:)` to `leave(depth:)`; the zero pattern of the lane has no frame and refuses every bracket, so it can be a kcore per-CPU variable. (1) What a frame holds is decided from the XCR0 the kernel runs under, not fixed at x87, SSE and AVX: a VEX-encoded instruction clears bits 511:256 of the register it writes, so on a machine with the AVX-512 components enabled (AX-059) a 1024-byte frame of components 0 to 2 would hand a thread back its ZMM registers with the upper halves gone. `X64KernelFloatingPointState(xcr0:avx512:)` answers XSAVE mask 7 and 1024 bytes without AVX-512, and mask 0xe7 with the machine's CPUID leaf 0xD image size rounded up to 64 bytes with it; it refuses an XCR0 with part of either set or AVX-512 without the leaf 0xD evidence. APX registers and AMX tiles are left out: they are not vector state that kernel code built for general-purpose registers reaches from a bracket, and the context switch and lazy path own them. (2) `enter` clears the 64-byte XSAVE header of the frame before XSAVE, because the standard form writes only XSTATE_BV and XRSTOR faults on any other header bit; frame memory is therefore not required to be zero. (3) After the save `enter` executes FNINIT and loads MXCSR 0x1f80 (`tarwin_x64_fp_kernel_defaults`, listed in `floating-point.symbols` for the image gate of AX-058): the spec is silent on the control state kernel vector code runs under, and inheriting the interrupted code's rounding mode, flush-to-zero, denormals-are-zero or unmasked exceptions would make kernel results depend on the user thread. `leave` is XRSTOR of the same mask, which overwrites every register the kernel code used. Both run with interrupts off and put the flag back. (4) The exception entry saves components 0 to 2 of what it interrupts, so on a machine without AVX-512 a handler's bracket cannot disturb the code it interrupted even before its own `enter`; with AVX-512 the handler's frame is what keeps the interrupted code's upper halves, ZMM16 to ZMM31 and mask registers. `tests/KernelFloatingPointProbe/run.sh` executes it on QEMU with frames handed over dirty: kernel vector code in a level-0 bracket interrupted by local APIC timer handlers that open level-1 brackets, brackets nested by call to level 2, refused levels, and the user's vector registers, x87 stack, MXCSR and x87 control word compared at the end. The image enables the AVX-512 components when the processor has them and then uses ZMM0 to ZMM31 and the mask registers; the machine this was developed on has none, so the wide frame has been executed nowhere yet and is held by the host tests of the state's mask and size only.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2690, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
