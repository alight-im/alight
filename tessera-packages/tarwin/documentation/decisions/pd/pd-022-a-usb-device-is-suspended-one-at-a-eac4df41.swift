import DocKit

/// DocKit conversion of `PD-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-022 — A USB device is suspended one at a time, leaf before hub: suspend(slot:remoteWakeup:)…", path: "tarwin/decisions/pd/pd-022-a-usb-device-is-suspended-one-at-a-eac4df41")
enum DecisionPD022AUsbDeviceIsSuspendedOneEAC4DF41 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A USB device is suspended one at a time, leaf before hub: `suspend(slot:remoteWakeup:)` arms remote wakeup when asked and the configuration offers it (DEVICE_REMOTE_WAKEUP, or FUNCTION_SUSPEND per function on a SuperSpeed device), stops every endpoint with the suspend flag, completes what was queued as `cancelled`, and puts the port's link in U3. A hub is refused while anything below it runs and is armed whenever something below it is, whatever the caller asked. Transfers to a suspended device are refused. `resume(slot:)` is refused below a suspended hub. A device that wakes itself is resumed by `service()`, which reports `wokeUp`, hub before device; remote wakeup is disarmed on every resume. Nothing is resubmitted for the class driver: `UsbHIDDriver.resumed()` and the ring's `wokeUp` record let it ask again. Only a session bound to the device node may suspend or resume it over the ring.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 16.1 maps a driver's Idle and Standby to USB suspend and 16.2.3 orders a provider after its dependents, but neither says what happens to transfers in flight or who restarts them. A transfer left queued across a suspend would complete at an arbitrary later time with data from before or after the sleep; cancelling makes the boundary visible and leaves one rule for every class. Arming a hub for the device below it is required for that device's wakeup to travel, so it cannot be left to the caller.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2338, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
