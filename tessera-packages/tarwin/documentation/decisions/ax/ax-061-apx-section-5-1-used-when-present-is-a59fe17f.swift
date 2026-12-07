import DocKit

/// DocKit conversion of `AX-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-061 — APX (section 5.1, used when present) is given to user code as eager thread state in the…", path: "tarwin/decisions/ax/ax-061-apx-section-5-1-used-when-present-is-a59fe17f")
enum DecisionAX061ApxSection51UsedWhenA59FE17F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        APX (section 5.1, used when present) is given to user code as eager thread state in the extended XSAVE image (`tarwin-arch-x64/Sources/TarwinArchX64/EagerAPXState.swift`). (1) APX is usable where CPUID.7.1:EDX[21] and CPUID.D.0:EAX[19] are both set on every CPU; `x64XCR0APXMachineValue` then adds XCR0 bit 19 and refuses a value with an MPX component (bits 3 and 4), which shares the registers' storage. (2) The kernel image stays an `x64.v3` image and never names R16...R31, so trap, interrupt and system-call entry save and restore nothing for them: the interrupted thread's values stay in the registers until that thread returns or is switched out. (3) A machine with APX enabled switches every thread with `switchX64MachineContextAPX` (or its between-jobs form), whose image is the standard-format XSAVE area holding x87, SSE, AVX, APX and, where the machine also exposes them, the three AVX-512 components (`X64APXStorageLayout`, built from CPUID.D.19 and the AVX-512 layout of AX-033). The privileged switch accepts exactly three masks: the AVX-512 set of AX-033, the baseline set with APX, and both; AMX stays lazy and outside all of them. A first-entered thread's zeroed image gives it R16...R31 as zero. (4) A stopped thread's R16...R31 are read and set in its image by `register(_:in:)` and `setRegister(_:to:in:)`; an image that does not hold the component reads as zero, and the first set makes the other fifteen registers explicit zeros.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec lists APX as used when present and the loader admits `x64.apx` images (LD-096), so a thread's R16...R31 must survive preemption and must not carry one process's values into another. They are general registers, which section 12.10 does not allow to be lazy. Saving them in the trap frame would lengthen every entry for registers the kernel does not touch; XSAVE component 19 at context switch moves them only when the thread changes, with the instruction that already moves the vector state. The component ends beyond the baseline context's 1 KiB image, so APX uses the separate-image switch that AVX-512 introduced, and its mask check was widened rather than removed so that an AMX or partial mask still traps. No emulator available to the package's probes implements APX; the layout, XCR0 and thread-state rules are host-tested and the widened assembly is exercised by the existing context-switch probe on its AVX path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2686, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
