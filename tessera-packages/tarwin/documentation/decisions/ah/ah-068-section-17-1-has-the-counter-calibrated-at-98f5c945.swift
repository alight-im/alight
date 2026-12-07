import DocKit

/// DocKit conversion of `AH-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-068 — Section 17.1 has the counter calibrated at boot against the firmware-reported frequency…", path: "tarwin/decisions/ah/ah-068-section-17-1-has-the-counter-calibrated-at-98f5c945")
enum DecisionAH068Section171HasTheCounter98F5C945 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 17.1 has the counter calibrated at boot against the firmware-reported frequency "and, where available, a second reference", and section 5.2 has a UEFI machine described by ACPI tables; neither says how a hosted machine presents that reference to a kernel that finds it the way it does on hardware, and the hosted machine had it only as a call (`readReferenceTimer`, AH-044) with the finding and the reading already done. `HostedEventTimer` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/EventTimer.swift`) is a high precision event timer in the IA-PC HPET register layout, a `HostedDeviceRegisters` device of 1024 bytes: capabilities that state the period in femtoseconds (at most 100 ns), the width of the main counter and the number of comparators (1 to 24, what the block has registers for); a configuration register whose bit 0 runs the main counter, which firmware may leave halted at zero; and the main counter, counted on the machine counter at the stated period with the oscillator's own error. The block takes 4- and 8-byte accesses; another width reads zero, stores nothing and is counted. A read of the main counter takes the time the hardware states, so a 64-bit count read as two halves tears when the low half wraps between them, which the kernel's high-low-high read has to find. The main counter is written only while halted (a store while it runs is ignored and counted), since the HPET specification leaves that undefined and a reference that jumps under a calibration would be a fault of the model, not of the kernel. The comparators hold their value and their enable, trigger and 32-bit mode bits and can raise nothing: the capabilities offer no controller input, no message delivery, no periodic mode and no legacy replacement route, and the interrupt status reads zero. The machine's deadlines are the per-CPU comparators; an event timer that also interrupted would be a second source of deadlines no section asks a kernel to use. `acpiTables` given a `HostedACPIEventTimer` (the block and a page-aligned physical base) writes the HPET table (the block identity, the registers in system memory, a 4 KiB page of its own, no minimum periodic tick) and refuses a block that overlaps memory, a device or a configuration space, or that is another machine's. The device tree states no event timer: SoC platforms have none. `HostedPlatformTimerBus` and `HostedACPITables.byte(at:)` match tarwin-time's `PlatformTimerBus` and `FirmwareTableMemory` member for member: the counter as the calling CPU reads it, the block's registers by physical address in whole 32-bit words from a CPU, no I/O ports (so the hardware-reduced fixed description names no power-management timer), and a spin hint that passes no time, since a manual counter moves only when the test or a read with a stated cost moves it. On a machine that is over the block is gone: loads read all ones, stores are lost and the bus reads nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        5.2, 6.6, 17.1
        """#)

        DocText("Ledger status").docHeading(1).tocID("ledger-status-1")

        DocMarkdown(#"""
        Accepted
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2076, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
