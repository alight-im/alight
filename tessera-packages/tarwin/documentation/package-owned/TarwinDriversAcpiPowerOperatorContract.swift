import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/acpi-power/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "ACPI power devices", path: "tarwin/drivers/acpi-power/operator-contract")
enum TarwinDriversAcpiPowerOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The drivers of the standard power devices ACPI firmware describes
        (DeviceKit.md 6.4 and 14.1): the control-method battery (`PNP0C0A`), the
        power adapter (`ACPI0003`), the lid (`PNP0C0D`), and the power and sleep
        buttons (`PNP0C0C`, `PNP0C0E`). They have no registers of their own: each
        is a few control methods firmware evaluates, usually against the embedded
        controller (`drivers/acpi-ec`), and a notification when something changed.

        - `ACPIPowerDevices` holds the drivers.
          - `ACPIDeviceMethods` is how a driver evaluates its device's control
            methods, and `ACPIPowerEnvironment` what it needs from its process:
            the methods of its slot's device, the time, and a way to wake the
            family's clients.
          - `ACPIPowerDriver<Unit>` is the DeviceKit `Driver` all four share:
            matching on `acpi.hid` or `acpi.cid`, start, stop, suspend and resume.
            `notified(_:)` is where the process hands it what firmware notified.
          - `ACPIBattery` offers the `Battery` family (`BatteryEndpoint`). It reads
            `_BIX`, or `_BIF` where firmware has only that or its `_BIX` is
            malformed, when it starts and when firmware says the information
            changed, and `_BST` on every status notification.
            `BatteryReading` is the result in units that do not depend on the
            firmware: percent, milliwatt-hours, milliwatts, milliamperes, health,
            seconds to empty or to full, and the charge state as `PowerInfo`
            numbers it (LibTessera.md 18.1). What firmware says it does not know
            stays unknown. `setAlert(atPercent:)` is `_BTP`, armed again on each
            reading.
          - `ACPIAdapter` offers the `Charger` family as far as an ACPI adapter
            goes: whether external power is connected (`_PSR`).
          - `ACPILid` offers the lid switch (`_LID`) under the `Sensors` family.
          - `ACPIButton` offers the `Input` family: a press is a HID System Control
            report (System Power Down or System Sleep, pressed then released) on
            the ring to the input service. A button notified while suspended
            reports System Wake Up after resume.
          - `PowerSupplySummary` is the arithmetic from every battery's and
            adapter's reading to the machine's figures: one percentage weighted by
            capacity, one state, external power, time left and draw.
        - `ACPIPowerFirmware` joins the drivers to `drivers/platform`.
          - `ACPINamespaceMethods` evaluates a device's methods with the platform's
            AML interpreter; `ACPIPlatform.powerDevices` lists the devices.
          - `ACPINotificationRoutes` carries the `PlatformChange`s of an event to
            the driver of the device each names and returns the rest. Drivers of
            other ACPI objects (`drivers/acpi-thermal`) attach to it by path and
            read their firmware through the same `ACPIDeviceMethods`.

        A reading is held by the driver and changes only when firmware notifies,
        when the device resumes, or when a client asks (`refresh`). A reading that
        did not change keeps its generation and wakes nobody. A device whose
        firmware fails reads as unknown, never as it last was, and is read in full
        the next time.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        Nothing here has run against hardware. The tests run firmware compiled by
        ACPICA's `iasl` (the source is in `tests/ACPIPowerDevicesTests/Laptop.swift`)
        on the platform's interpreter, with the drivers started on the nodes the
        platform enumerates from it, and decode generated malformed answers.
        `ScaleTests` measures a status notification (the same method evaluations
        the first time and the twenty-thousandth), a notification finding its
        driver among 4,096, and the summary per battery.

            nice -n 10 swift test -j 2 --filter ACPIPowerDevicesTests
        """#)

        // tarwin-operator-conversion-source-end
    }
}
