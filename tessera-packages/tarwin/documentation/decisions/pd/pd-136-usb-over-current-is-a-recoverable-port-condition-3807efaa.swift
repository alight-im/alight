import DocKit

/// DocKit conversion of `PD-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-136 — USB over-current is a recoverable port condition, not PD-009's enumeration refusal.", path: "tarwin/decisions/pd/pd-136-usb-over-current-is-a-recoverable-port-condition-3807efaa")
enum DecisionPD136UsbOverCurrentIsARecoverable3807EFAA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB over-current is a recoverable port condition, not PD-009's enumeration refusal. While a root or hub port reports the condition, the driver retracts any configured device on it, never resets or enumerates the port, and reports one `refused` event when the attachment or condition is newly seen. When the over-current change reports recovery — including a pulse that is already over by the time the port is serviced — the driver restores port power, waits the hub's power-good time where the USB hub class defines one, and enumerates what is connected without requiring a physical unplug. The device after recovery is treated as electrically new even if the attach bit never cleared.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 requires USB3 and USB2 port handling but does not say how over-current composes with hot-plug publication. Treating it as an ordinary enumeration failure would make recovery impossible until unplug, while merely clearing the change bit would leave a configured slot bound to a device whose power and reset state the port no longer proves. Electrical re-attachment is the conservative composition and matches the existing rule that a connection-status change re-enumerates. The event remains `refused` because no attachment is published; unlike descriptor or admission refusals it is retried on the port condition's own recovery report. Tests: `SimulationTests.testARootPortRecoversFromOvercurrentWithoutUnplugging` and `testAHubPortRecoversFromOvercurrentWithoutUnplugging`. No separate benchmark is meaningful: handling one port change is bounded by that port, and recovery touches only the recovering port.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3070, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
