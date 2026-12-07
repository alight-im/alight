import DocKit

/// DocKit conversion of `PD-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-040 — PD-036 defined only the device side of the I2C family.", path: "tarwin/decisions/pd/pd-040-pd-036-defined-only-the-device-side-of-fb589bc0")
enum DecisionPD040Pd036DefinedOnlyTheDeviceFB589BC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PD-036 defined only the device side of the `I2C` family. The controller side is `I2CController.transfer(to:write:readLength:)` in `drivers/i2c-hid/Sources/I2CBus`: the same transaction and error contract, to any `I2CTarget` (address, ten-bit flag, highest SCL rate) on the bus. `I2CFamily.Implementation` is now `any I2CController` and `Client` stays `any I2CDeviceEndpoint`; `I2CScopedDevice` is the client the manager builds when it answers a device driver's `connect`, from the controller's implementation and the `.i2c` resource of the device's node (PD-039).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A controller serves every device on its bus, while DeviceKit 10.3 scopes a device's driver to its own address. Putting the scoping in a value the manager builds keeps device drivers unable to name another address and keeps controller drivers free of per-device state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2454, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
