import DocKit

/// DocKit conversion of `PD-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-064 — The PinControl family (DeviceKit.md 14.3) is defined in drivers/scmi's PlatformServices…", path: "tarwin/decisions/pd/pd-064-the-pincontrol-family-devicekit-md-14-3-is-20f3030c")
enum DecisionPD064ThePincontrolFamilyDevicekitMd1420F3030C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `PinControl` family (DeviceKit.md 14.3) is defined in `drivers/scmi`'s `PlatformServices` target beside `Clock`, `Regulator`, `Reset` and `PowerDomain`. Its unit is a pin state: a node below the controller that firmware references by phandle (`pinctrl-0` and the like), numbered on the controller and found by that handle. A selected state holds its pins, and a state that needs a pin another selected state holds is refused with `invalidRequest` and nothing written; `select(state:replacing:)` moves a device from one of its states to another in one step, in which shared pins go straight to the new function. A pin's configuration (bias, input Schmitt trigger, drive strength, slew rate, low power mode) can be read and changed member by member. The manager is the only client.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 14.3 and Tarwin.md 19.2 name the family and say who provides it, not its operations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2515, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
