import DocKit

/// DocKit conversion of `TS-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-119 — The rv64 run of the multiprocessor scheduling probe…", path: "tarwin/decisions/ts/ts-119-the-rv64-run-of-the-multiprocessor-scheduling-probe-2ad83817")
enum DecisionTS119TheRv64RunOfTheMultiprocessor2AD83817 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 run of the multiprocessor scheduling probe (`tarwin-sched/tests/Rv64SMPSchedulingProbe`) has its own four-hart machine-mode firmware (`Monitor.S`, `Calls.swift`) in the scheduler's test directory, compiled together with the architecture package's instruction emulation (`tarwin-arch-rv64/tests/PreemptionProbe/Monitor.swift`), which it does not copy. The firmware answers the base extension's probe, hart state management (start, status) and the interprocessor-interrupt extension, so harts 1 to 3 are started by the kernel's own `startStoppedRvHart`. The reschedule interrupt is the supervisor software interrupt raised through the firmware's interprocessor-interrupt call, and the probe's trap dispatch clears it; the kernel's own interprocessor interrupts (`rvSendKernelIPI`) are messages to a hart's interrupt file and are not exercised. The scenario's spin hint is a firmware call that waits in machine mode on an interrupt the hart has just made pending for itself, which returns at once on hardware and makes the instruction-counted emulator run its other harts before coming back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The single-hart firmware of the architecture package parks every hart but the first and has no call that starts or interrupts one, and that package is not the scheduler's to change. QEMU 6.2 has no interrupt files (AIA), so an interrupt-file message cannot be delivered there; the software interrupt is the standard way to interrupt a hart without them and reaches the scheduler through the same `rescheduleInterrupt` entry. Under `-icount` the emulator runs one hart at a time and changes hart only when one waits, so a hart spinning on the composition lock would otherwise spin through its whole turn while the holder cannot run; for the same reason the interrupts-masked windows the probe prints include other harts' turns and are not a section 12.9 measurement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1629, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
