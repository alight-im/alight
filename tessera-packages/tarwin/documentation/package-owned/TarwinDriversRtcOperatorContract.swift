import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/rtc/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Real-time clock drivers", path: "tarwin/drivers/rtc/operator-contract")
enum TarwinDriversRtcOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space drivers for the `RealTimeClock` family (DeviceKit.md
        section 14.3: wall-clock persistence for the time service).

        | Driver | Hardware | Matched by |
        | --- | --- | --- |
        | `PL031Clock` | ARM PrimeCell PL031 | `dt.compatible` `arm,pl031` |
        | `GoldfishClock` | Goldfish RTC (RISC-V and Android virtual boards) | `dt.compatible` `google,goldfish-rtc` |
        | `MC146818Clock` | PC CMOS clock | `acpi.hid` `PNP0B00` |
        | `ACPITimeAlarmClock` | ACPI Time and Alarm device (firmware's clock on machines without a CMOS clock) | `acpi.hid` `ACPI000E` |

        `RealTimeClock` reads and sets the time in UTC and arms one wake alarm. An
        alarm that is not strictly in the device's future is refused, never fired at
        once; `serviceInterrupt()` acknowledges the device and reports whether the
        alarm was the cause. `CivilTime` is the constant-time calendar arithmetic the
        CMOS clock needs.

        `RealTimeClockDeviceDriver` is the DeviceKit driver (`Driver`, DeviceKit.md
        section 8.2) around them. `probe` accepts a node firmware names as one of the
        four clocks; `start` turns the node's slot into registers or a port block and
        an interrupt through `ClockSlot` (the driver runtime's side of the slot
        grant), builds the clock, binds the interrupt and registers a
        `RealTimeClockEndpoint` as the `RealTimeClock` family on the node.
        `interruptDelivered()` is called by the process's port loop for each
        interrupt notification: it acknowledges the device, runs the alarm handler,
        then completes the interrupt. `manifestEntry` is the driver's entry for its
        package manifest.

        The alarm is the system's wake source, so it stays armed across `suspend` and
        across a stop for update, shutdown or restart; unbinding and
        `prepareForRemoval` cancel it, and a removed device is never touched again. A
        clock without an interrupt keeps time but refuses alarms and reports
        `power.wakeCapable` false.

        The CMOS driver follows the encoding firmware left in register B (BCD or
        binary, 12- or 24-hour), never returns a snapshot torn by an update, treats a
        clock that lost power as a hardware error rather than a time, and refuses
        alarms a day or more ahead because the chip compares time of day only.
        """#)

        DocText("The Time and Alarm device").docHeading(1).tocID("the-time-and-alarm-device")

        DocMarkdown(#"""
        `ACPITimeAlarmClock` has no registers and no interrupt: it is the device's
        control methods (ACPI 6.4 section 9.18), which the driver's process gives it
        as a `ClockFirmware` through `ClockSlot.firmware` (`PlatformClocks` in
        `drivers/platform` implements it over the AML namespace). Decision PD-084.

        On the native kernel the same methods travel through
        `DeviceSlot.firmwareCall` as the device's fixed scalar service table
        (decision PD-132): one service per method, with the fixed sixteen-byte time
        buffer of `_GRT` and `_SRT` packed little-endian into two words. No memory
        reference crosses the driver boundary. `NativeClockSlot` implements that
        wire in `NativeClockFirmware`; x64 CMOS I/O ports still fail closed because
        the kernel slot contract grants no port block.

        - A device that reports no real time (`_GCP` bit 2) is refused: wake timers
          alone are not a clock.
        - Firmware keeps local time with a zone. It is read as UTC through the zone
          (no zone means UTC) and written as UTC with zone 0.
        - The one alarm is programmed into both of firmware's timers (AC and DC), so
          it wakes the machine on either power source. The timers count down from
          when they are programmed, so setting the time programs them again and the
          alarm keeps its instant.
        - The alarm arrives as the device's wake notification: whoever runs the
          platform's event methods calls `firmwareNotified(_:)`. The driver also
          asks the timers when it resumes, so a wake whose notification was lost is
          still reported, once.
        - A device without timers keeps time, refuses alarms and reports
          `power.wakeCapable` false.

        Nothing here has run against a real machine's firmware, and QEMU models no
        Time and Alarm device: `TimeAlarmTests` run the clock against a Swift model
        written from the ACPI specification, and `ClockFirmwareTests` in
        `drivers/platform` run it on ASL compiled by iasl. The driver publishes the
        defined `_GCP` bits as `acpi.timeAlarmCapabilities`, so the power service
        knows whether expiration status survives S4 or S5 and which timer reaches
        those sleeps on which power source before it chooses the alarm for a sleep.
        """#)

        DocText("RTCSimulation").docHeading(1).tocID("rtcsimulation")

        DocMarkdown(#"""
        `RTCSimulation` is the register-level Swift device model of DeviceKit.md
        section 20.3: `SimulatedPL031`, `SimulatedGoldfishRTC` and
        `SimulatedMC146818` implement the three hardware clocks' registers, virtual
        time, alarm latches and interrupt levels. Each model counts the driver's
        accesses and lists in `findings` what the hardware leaves undefined. The
        CMOS model keeps time in all four BCD/binary and 12/24-hour encodings,
        implements SET, the update-in-progress window, century rollover and the
        alarm registers' don't-care fields without multiplying a year-9999 date
        into nanoseconds (which would overflow); its 12-hour alarm uses the alarm
        register's own AM/PM bit, the correct hardware behavior QEMU 8 lacks.
        `SimulationTests` run the whole clock contract against the models without
        an emulator and fuzz hostile CMOS contents.

        Tests: `swift test --filter RealTimeClockDriverTests`. `ClockDeviceTests` run
        each driver against QEMU's device models under the qtest accelerator
        (`qemu-system-aarch64`, `-riscv64`, `-x86_64` on `PATH`, or
        `TARWIN_QEMU_AARCH64`, `TARWIN_QEMU_RV64`, `TARWIN_QEMU_X64`); they skip when
        the emulator is missing or built without qtest. `DriverTests` run the driver
        through a `DriverContext` on the same models; `testServiceCostStaysFlat` is
        the benchmark. `FaultTests` script the failures an emulator cannot produce.
        `TimeAlarmTests` cover the Time and Alarm device; its benchmark is
        `testFirmwareWorkPerOperationStaysFlat`.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
