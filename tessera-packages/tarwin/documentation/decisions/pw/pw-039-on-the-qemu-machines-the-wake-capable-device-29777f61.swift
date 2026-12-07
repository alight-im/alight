import DocKit

/// DocKit conversion of `PW-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-039 — On the QEMU machines the wake-capable device of power.wake is the machine's alarm…", path: "tarwin/decisions/pw/pw-039-on-the-qemu-machines-the-wake-capable-device-29777f61")
enum DecisionPW039OnTheQemuMachinesTheWake29777F61 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the QEMU machines the wake-capable device of `power.wake` is the machine's alarm device behind its interrupt controller: the PL031 on GICv3 shared interrupt 34 (aarch64), the Goldfish RTC on PLIC source 11 (rv64) and HPET comparator 1 routed to an I/O APIC input above the legacy ones (x64). Its line is level-sensitive and stays disabled at the controller except while a registered, enabled interrupt wake source for the device is armed for a sleep; a line raised before the sleep is asked for wakes the machine as soon as it idles. A wake by the device counts only when the processor took that interrupt and the registration validated it. On rv64 the PLIC threshold is rewritten after the enable bit changes, because QEMU's controller before 7.0 decides the external interrupt again only then.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.2 says wake-capable device interrupts wake the system and names no device. The machines boot with `-nodefaults`, so the one device every one of them has that raises an interrupt on its own, later, through the interrupt controller is the alarm; gating the line at the controller is what makes "registered" mean something on the machine. A serial transmit interrupt is caused by the sleeper and the legacy RTC alarm is one-second coarse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1823, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
