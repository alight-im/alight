import DocKit

/// DocKit conversion of `PD-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-134 — USB bus-power accounting is live aggregate state at every bus-powered hub.", path: "tarwin/decisions/pd/pd-134-usb-bus-power-accounting-is-live-aggregate-state-68e83cb4")
enum DecisionPD134UsbBusPowerAccountingIsLive68E83CB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB bus-power accounting is live aggregate state at every bus-powered hub. The upstream port's current first pays the hub's internal draw — its selected configuration's `bMaxPower`, with the hub descriptor's `bHubContrCurrent` as a lower bound — and then the selected configuration draw of every device below it. Each device's charge propagates upward through consecutive bus-powered hubs and stops at a self-powered hub; removal releases it. A downstream port of a bus-powered hub still has only one unit load (100 mA for USB 2, 150 mA for USB 3), so unused aggregate power never makes one port high-power. Admission is first-come in enumeration order, and PD-009's refusal retry rule is unchanged. Charging is proportional only to the hub depth above the device, which USB limits to six downstream links.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 requires USB power budgeting and PD-009 fixed per-port limits, but USB 2.0 §7.2.1.1 makes the total through a bus-powered hub the sum of its controller, non-removable functions and downstream ports, while §11.23.2.1 says a bus-powered hub's `bMaxPower` excludes external downstream ports and reports `bHubContrCurrent` separately. Per-port admission alone can therefore overcommit the upstream wire, yet adding `bHubContrCurrent` to `bMaxPower` would double-count the controller. Charging each configured descendant once through the bus-powered ancestor chain is the exact composition of those facts; non-removable functions either report their own power as downstream devices or report zero when the hub includes them. Tests: `SimulationTests.testABusPoweredHubBudgetsThePowerBelowIt`, `testPowerBelowNestedBusPoweredHubsIsChargedThroughEachOne` and `testPowerBelowASelfPoweredHubDoesNotPassThroughItsBusPoweredParent`; `testAControllerThatLosesPowerInSleepFindsHubsAndDevicesAgain` covers restart accounting. No separate benchmark is meaningful: hub depth and port count are fixed hardware bounds, and the accounting never scans children.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3054, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
