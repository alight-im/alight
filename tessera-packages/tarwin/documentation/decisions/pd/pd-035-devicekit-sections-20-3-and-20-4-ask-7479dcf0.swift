import DocKit

/// DocKit conversion of `PD-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-035 — DeviceKit sections 20.3 and 20.4 ask for register-level Swift device models and…", path: "tarwin/decisions/pd/pd-035-devicekit-sections-20-3-and-20-4-ask-7479dcf0")
enum DecisionPD035DevicekitSections203And207479DCF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit sections 20.3 and 20.4 ask for register-level Swift device models and two-sided fuzzing but do not say where a model lives or what it checks. The USB model (`UsbSimulation`, in the USB driver package) stands in for the three things the driver is given (register block, DMA memory, delay), so the driver under test is the shipped one with nothing replaced. It models devices at the level of transactions (what a device answers to a setup, an IN or an OUT), not of bus signalling, and time is virtual: it advances only when the driver waits or a test says so. The model is also the oracle: it records as findings what hardware would punish silently (memory the driver does not hold, a wrong slot or endpoint context, requests out of order). In device-response fuzzing a controller whose registers or events were falsified is only required not to make the driver trap, spin, touch foreign memory or misdeliver; completion of every transfer and retraction of every device is required when only devices misbehaved, since a controller that hides an event leaves nothing to find it by. The driver reads USBSTS on every service call and treats a controller that stopped on its own (HCH, HSE or HCE) as dead, so that a silent controller reaches the watchdog as a failure instead of as nothing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2444, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
