import DocKit

/// DocKit conversion of `PD-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-084 — The ACPI Time and Alarm device (ACPI000E, ACPI 6.4 section 9.18) is a clock of…", path: "tarwin/decisions/pd/pd-084-the-acpi-time-and-alarm-device-acpi000e-acpi-471c041e")
enum DecisionPD084TheAcpiTimeAndAlarmDevice471C041E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The ACPI Time and Alarm device (`ACPI000E`, ACPI 6.4 section 9.18) is a clock of `drivers/rtc` (`ACPITimeAlarmClock`) reached only through its control methods (`ClockFirmware`; `drivers/platform`'s `PlatformClocks` gives them from the AML namespace). A device whose `_GCP` reports no real time is not a `RealTimeClock`: its timers alone cannot be given an instant. `_GRT`'s local time is read as UTC by adding its time zone (the minutes local time lags UTC); the daylight flags change nothing, since the zone moves with daylight saving time; a time with no zone (2047) is UTC, as PD-005 has it for the CMOS clock. The driver writes UTC with zone 0 and daylight 0. The one wake alarm is programmed into every timer firmware implements (AC and DC) with the same count of seconds and expired-timer policy 0, so it is honored on either power source (ACPI 9.18.14); the timers count from when they are programmed, so the driver programs them again when the time is set, and an alarm the new time has passed fires at the next second. The alarm arrives as the device's wake notification (`Notify (device, 2)`, `RealTimeClockDeviceDriver.firmwareNotified`), and the driver also asks the timers on resume; expired status is cleared when read, because an expired timer wakes the machine again as soon as it sleeps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names no clock hardware; Arm laptops and hardware-reduced ACPI machines have no CMOS clock, and firmware's device is the only portable way to their clock and their timed wake.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2580, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
