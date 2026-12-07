import DocKit

/// DocKit conversion of `PD-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-096 — UCSIDriver (drivers/usb-typec) drives the USB Type-C Connector System Software…", path: "tarwin/decisions/pd/pd-096-ucsidriver-drivers-usb-typec-drives-the-usb-type-9af29d68")
enum DecisionPD096UcsidriverDriversUsbTypecDrivesThe9AF29D68 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `UCSIDriver` (`drivers/usb-typec`) drives the USB Type-C Connector System Software Interface controller that ACPI firmware describes as `PNP0CA0` (UCSI 1.2 data structures; the first 16 bytes of MESSAGE_IN are read and MESSAGE_OUT is not used, which is what the commands sent need under every UCSI version). The driver never waits: it advances on the controller's notification (`Notify` 0x80) and on a deadline it sets through its environment, one command in flight at a time, each acknowledged before the next. After PPM_RESET the reset-complete indication is looked for on a later poll, never in the read that follows the write. A connector-change indication is believed only in a read made because of a notification. The details of a connection (power objects four at a time, cable, alternate modes two at a time, up to `UCSILimits`) are read only where GET_CAPABILITY says the controller has them, and a connection is published once, when its chain of reads has ended, so a plug is one change for clients. A command that fails is followed by GET_ERROR_STATUS, whose bits become the request's refusal. A command not completed in time is cancelled; a controller that does not answer the cancel is reset, a limited number of times, and then marked failed until a client asks for a refresh. Whenever the controller is reset, failed or suspended every port reads unknown (never as it last was) and a pending request ends as cancelled. Suspend at any state other than on stops commands; resume resets the controller and reads everything again, since what was plugged in may have changed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2592, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
