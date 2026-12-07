import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/acpi-thermal/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "ACPI thermal zones and fans", path: "tarwin/drivers/acpi-thermal/operator-contract")
enum TarwinDriversAcpiThermalOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The drivers of the thermal objects ACPI firmware describes (DeviceKit.md
        6.4 and 14.2, ACPI 6.5 section 11): thermal zones and fans (`PNP0C0B`),
        and the active cooling between them.

        The kernel reads the same zones for its own policy, which gives up
        performance as temperature rises (Tarwin.md section 26.4,
        `tarwin-power`). It does not run fans. That is what is here, with the
        `Thermal` family through which the rest of the system reads temperatures
        and fan speeds.

        - `ACPIThermalDevices` holds the drivers.
          - `ACPIThermalEnvironment` is what a driver needs from its process: the
            control methods of its node's object, the time, a way to wake the
            family's clients, and a one-shot poll. Everything is named by node: a
            thermal zone is not a device and has no device slot.
          - `ACPIThermalZoneDriver` offers a zone under the `Thermal` family
            (`ThermalZoneEndpoint`). It reads the trip points (`_CRT`, `_HOT`,
            `_PSV`, `_AC0` to `_AC9`), the devices of each active trip point
            (`_ALx`), passive-cooling evidence (`_PSL`, `_TC1`, `_TC2`, `_TFP`,
            `_TSP`, `_MTL`), zone association evidence (`_TZD`, `_TSN`), the zone's
            name (`_STR`), thermal relationships (`_ART`, `_TRT`) and the polling
            period (`_TZP`) when it starts, when firmware says they changed
            (`Notify` 0x81, 0x82, 0x83) and on resume; it reads the temperature
            (`_TMP`) on `Notify` 0x80, on each poll and when a client asks. `_SCP`
            is exposed as an explicit cooling-policy operation and causes the same
            full re-read. Temperatures are millidegrees Celsius, converted as the
            kernel converts them. `_RTV` is honoured before any of them is read:
            a relative zone's critical trip point is the absolute zero reference
            and every other temperature is its unsigned offset below that
            reference; ACPI gives the interface no above-critical representation.
          - `ThermalTrips.cooling(at:)` is what a temperature asks of each cooling
            device the zone names (`CoolingRequest`): nothing below the coolest
            trip point that lists the device, the hottest one reached otherwise,
            and everything when the temperature is not known. When `_ART` exists it
            is authoritative in place of `_ALx`; requests carry its exact maximum
            fan percentage for the reached trip point.
          - `ACPIFanDriver` offers a fan under the `Thermal` family
            (`CoolingDeviceEndpoint`): what it is (`_FIF`), its curve (`_FPS`),
            what it is doing (`_FST`), and `setCooling`, which is `_FSL` with the
            state firmware names for the trip point reached, or a proportional
            place on the curve or share of full speed where it names none. The
            revision-zero shapes are exact: duplicate or reserved `_FPS` trip
            points, out-of-range fine-control percentages and malformed `_FST`
            answers are refused. Advanced control exists only when all four
            advanced methods exist; a partial interface is ACPI 1.0 power control.
            Level zero turns any `_FSL` fan off whether or not its curve carries
            an explicit zero state. The fan keeps to its request across sleep and
            is left at full speed when its driver stops.
        - `ACPIThermalFirmware` joins them to `drivers/platform`.
          - `ACPIPlatform.thermalZones` finds the zones in the namespace and gives
            each the node description the platform process publishes it with;
            `ACPIPlatform.fans` lists the fan devices.
          - `ACPIThermalCooling` carries what the zones ask to the fans. A fan
            several zones name runs for the one that asks most; a fan is set only
            when what is asked of it changes; a fan that could not be set is tried
            again; a zone whose driver is gone has its fans at full speed.

        A zone firmware fails to answer for has no temperature, never its last
        one, and keeps the cooling devices it was known to have so that they are
        asked for everything.

        Not here: throttling processors from passive-cooling evidence, which is the
        kernel's performance policy; choosing a cooling policy, which belongs to
        the power service; interpreting `_TRT` reserved fields or inferring skin
        temperature; and acting on `_HOT` and `_CRT`, which the kernel does from
        its own reading.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        Nothing here has run against hardware. The tests run firmware compiled by
        ACPICA's `iasl` (the source is in `tests/ACPIThermalDevicesTests/Desktop.swift`)
        on the platform's interpreter: two zones and three fans, one of each kind
        of control, with the drivers started on the nodes the platform finds and
        general-purpose events raised for firmware's notifications. Malformed
        answers are written out by hand. `ScaleTests` measures a temperature
        notification and a fan set through firmware (and counts the method
        evaluations of each), a zone's change among 10 and among 10,000 zones
        (only the zone's own fans are set), what a zone with ten trip points
        asks, active-relationship cooling over a 256-entry table, and a
        notification finding its zone among a thousand routes.

            nice -n 10 swift test -j 2 --filter ACPIThermalDevicesTests
        """#)

        // tarwin-operator-conversion-source-end
    }
}
