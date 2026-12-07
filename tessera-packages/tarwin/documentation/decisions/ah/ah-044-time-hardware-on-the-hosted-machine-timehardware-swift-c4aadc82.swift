import DocKit

/// DocKit conversion of `AH-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-044 — Time hardware on the hosted machine (TimeHardware.swift, section 17.1).", path: "tarwin/decisions/ah/ah-044-time-hardware-on-the-hosted-machine-timehardware-swift-c4aadc82")
enum DecisionAH044TimeHardwareOnTheHostedMachineC4AADC82 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Time hardware on the hosted machine (`TimeHardware.swift`, section 17.1). The counter keeps counting nanoseconds (AH-006); what can differ is what firmware says about it. `installTimeHardware`, once and before any CPU is online, gives the machine the frequency firmware reports for the counter (right by default, wrong or absent when said so), a second reference, and a per-CPU counter skew. The second reference is a `HostedReferenceTimer`: a free-running count at its own frequency (at most 2^32 - 1 Hz) that wraps at a width of 8 to 64 bits, with an oscillator error in parts per billion against machine time and a read that takes a stated number of counter ticks (a manual counter moves by them; on the host's clock the read spins that long) and samples the count as it ends. `readCounter()` is the counter as the calling CPU's instruction reads it, the machine's counter plus that CPU's skew; comparators, the watchdog and every other part of the machine stay on `counter()`. The real-time clock belongs to the `HostedResetDomain`: unset until some boot sets it, read in whole seconds, set at the start of a second, counting the attached machine's counter, kept through suspend, soft reboot and warm and cold resets, and advanced by `passTime(seconds:)` while no machine is on the domain; between two machines on the host's clock it counts host time. A machine that is over reads and sets nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 requires the counter calibrated at boot against the firmware-reported frequency and a second reference, and the hosted counter was right by definition with nothing to check it against, so a kernel's refusal of a misreported frequency and tarwin-time's cross-CPU rendezvous could only be tested with scripted numbers. Keeping the counter in nanoseconds and making the report the variable leaves every existing use of counter ticks (watchdog, idle latencies, thermal lags) untouched. A wrapping, slow-to-read reference with its own error is what the power-management and platform timers a port corroborates against are; an ideal one would hide the extension and bracket arithmetic. The real-time clock sits in the reset domain because it is the one clock that outlives a reset, which is what a boot reads its first wall time from; whole seconds are what such clocks give. Skew is on the read only: a machine whose comparators also disagreed would be a different, and unsupported, machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2052, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
