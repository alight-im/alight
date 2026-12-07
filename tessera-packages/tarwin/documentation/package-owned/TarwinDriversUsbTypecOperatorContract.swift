import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-typec/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "USB Type-C", path: "tarwin/drivers/usb-typec/operator-contract")
enum TarwinDriversUsbTypecOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The `UsbTypeC` family and the driver of the port controller most machines
        have (DeviceKit.md 14.1): the USB Type-C Connector System Software
        Interface (UCSI) controller that ACPI firmware describes as `PNP0CA0`. The
        controller, usually part of the embedded controller, runs the ports and
        Power Delivery itself; the driver reads what it decided and passes on what
        the power service asks for.

        - `UsbTypeC` holds the family and the driver.
          - `UsbTypeCFamily` / `UsbTypeCEndpoint` is what the power service uses:
            for each port a held reading (`UsbTypeCPort`: what the port can do, its
            alternate modes, and the connection with its roles, partner, power
            mode, the source's offers as `PowerDataObject`s, the contract, the
            cable and the partner's modes), `refresh`, and `request` (data or power
            role swap, entering or leaving an alternate mode, a reset). A request
            returns at once; how it ended is in the port's reading.
          - `PowerDataObject` and `powerContract(request:offers:)` decode Power
            Delivery's objects into millivolts, milliamperes and milliwatts.
          - `UCSI` is the wire: the mailbox's layout, the commands and their
            encodings, and the decoders of the controller's answers.
          - `UCSIController` runs the controller: reset, notification enable,
            capabilities, then one status read per connector change, followed by
            the details the controller offers. It never waits: it moves on the
            controller's notification and on a deadline (`UsbTypeCEnvironment`).
            Commands that stay busy are cancelled; a controller that stops
            answering is reset and, if that does not help, marked failed until a
            client asks again.
          - `UCSIDriver` is the DeviceKit `Driver`: matching on `acpi.hid` or
            `acpi.cid`, start, stop, suspend and resume. The driver process hands
            it firmware's notifications (`notified`) and the passing of its
            deadline (`deadlinePassed`).
        - `UsbTypeCFirmware` is the mailbox as ACPI carries it: memory for the
          bytes and the device's `_DSM` to tell the controller of a command and to
          bring the mailbox up to date, evaluated on `drivers/platform`'s AML
          interpreter. `ACPIPlatform.typeCControllers` lists the controllers.
        - `UsbTypeCSimulation` is a policy manager for tests: ports, partners,
          chargers and docks, answering later, staying busy, failing commands and
          falling silent.

        A port whose controller was reset, failed or is suspended reads as unknown,
        never as it last was. A reading that did not change keeps its generation
        and wakes nobody.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        Nothing here has run against hardware, and no UCSI document is in the
        repository: the wire layout was written from the published UCSI 1.2
        structures and is checked only against this package's own simulated policy
        manager, so an error shared by both would not show. The Power Delivery
        decoders are tested against hand-built words following the PD 3.1 field
        tables. `FirmwareTests` runs the driver through firmware compiled by
        ACPICA's `iasl` (source in `tests/UsbTypeCTests/Firmware.swift`) on the
        platform's interpreter. `ScaleTests` counts commands per plug event (the
        same the first time and the twenty-thousandth, and with 1, 16 or 127
        ports), per request, and shows that reading a held port asks the controller
        nothing; it prints times without asserting them.

            nice -n 10 swift test -j 2 --filter UsbTypeCTests
        """#)

        // tarwin-operator-conversion-source-end
    }
}
