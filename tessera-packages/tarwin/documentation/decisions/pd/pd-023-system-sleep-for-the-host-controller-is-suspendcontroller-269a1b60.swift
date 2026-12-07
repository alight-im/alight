import DocKit

/// DocKit conversion of `PD-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-023 — System sleep for the host controller is suspendController(wake:) and resumeController().", path: "tarwin/decisions/pd/pd-023-system-sleep-for-the-host-controller-is-suspendcontroller-269a1b60")
enum DecisionPD023SystemSleepForTheHostController269A1B60 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System sleep for the host controller is `suspendController(wake:)` and `resumeController()`. Suspend puts every running device to sleep deepest first (remembering which it suspended, so devices their drivers had already suspended stay so), programs each root port's wake-on-connect, wake-on-disconnect and wake-on-over-current bits from the policy, stops the controller and has it save its state. Resume restores the registers and asks the controller to restore; when it reports a restore error, or reported a save error, the controller is reset and brought up as at boot, every device is reported `detached`, and the following `service()` enumerates the bus afresh. When state was kept, ports are examined for what changed during sleep (removals, arrivals, remote wakeups) and the devices suspended for the sleep are resumed shallowest first; a device that left is reported `detached`. While asleep every operation but `resumeController()` is refused. The extended frame counter moves forward across a reset so timestamps never repeat.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 16.3 requires every device suspended in power-plane order with wake-capable devices armed, and 16.4 gives the armed set to the power service; xHCI 1.2 section 4.23.2 defines save and restore but leaves recovery from a failed restore to software. A controller that lost power has forgotten every address and endpoint, so its devices are new devices: reporting them detached and enumerating again reuses the one path that already handles arrival, and stable identity (DeviceKit.md 5.2) rebinds drivers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2339, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
