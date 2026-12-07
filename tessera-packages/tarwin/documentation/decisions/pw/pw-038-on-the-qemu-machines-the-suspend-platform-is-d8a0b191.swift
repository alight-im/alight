import DocKit

/// DocKit conversion of `PW-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-038 — On the QEMU machines the suspend platform is: every other started processor parks in…", path: "tarwin/decisions/pw/pw-038-on-the-qemu-machines-the-suspend-platform-is-d8a0b191")
enum DecisionPW038OnTheQemuMachinesTheSuspendD8A0B191 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the QEMU machines the suspend platform is: every other started processor parks in the processor's wait-for-interrupt state (WFI, or HLT on x64) and leaves it only when the park request is withdrawn and an inter-processor interrupt arrives; memory self-refresh is the check that all of them are parked; the boot processor idles in the same state with its interrupts masked on aarch64 and rv64, where a pending enabled interrupt ends the wait and is then read from the interrupt controller, and with an interrupt window open for exactly the halt on x64, where the local APIC's in-service register says which vector arrived. Only the wake timer's own interrupt signals the wake gate; any other return from the wait is counted and the processor idles again, and 64 consecutive such returns end the park without a cause. The wake timers are the EL2 physical timer on aarch64, the SBI timer on rv64 and the local APIC timer, calibrated against the HPET, on x64; each is programmed never to fire before the requested Boot instant. The cycle plan on these machines is 10,000 suspend-to-idle cycles of 200 µs with a 50 µs tolerance, a 2 s resume bound and 3 recovery attempts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 names the parts of suspend-to-idle but an emulated machine has no memory controller and no platform sleep state, so the parts that exist there are the processors' idle state and the interrupt that ends it. Signalling the gate only from the acknowledged timer interrupt keeps a spurious return from being counted as a wake. PW-031 leaves the plan to the lab: the interval is short so 10,000 cycles fit a suite run, and the bound is wide because a shared host can deschedule the emulator for far longer than the kernel takes to resume.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1822, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
