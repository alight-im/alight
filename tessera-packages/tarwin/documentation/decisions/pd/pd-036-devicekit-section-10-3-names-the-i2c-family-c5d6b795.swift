import DocKit

/// DocKit conversion of `PD-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-036 — DeviceKit section 10.3 names the I2C family and says device drivers connect through the…", path: "tarwin/decisions/pd/pd-036-devicekit-section-10-3-names-the-i2c-family-c5d6b795")
enum DecisionPD036DevicekitSection103NamesTheC5D6B795 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit section 10.3 names the `I2C` family and says device drivers connect through the node's provider with asynchronous transfers completed through ports, but defines no interface, and no I2C controller driver exists. `drivers/i2c-hid/Sources/I2CBus` defines the device side as the HID driver needs it: `I2CDeviceEndpoint.transfer(write:readLength:)`, one waited transaction (write, repeated start, read) with the one device address the manager scoped the endpoint to, at most `I2CLimits` bytes each way, obtained with `connect(node: provider, as: I2CFamily.self)`. The answer is exactly the length asked for.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A HID over I2C exchange is a few bytes and each step depends on the answer to the last, so the class driver waits for each transaction; how the runtime maps that onto the family's port completions is the runtime's business, as for the other families' endpoints in these packages. Scoping the endpoint to the device keeps a class driver from addressing another device on the bus (section 10.3: a driver reaches only its own device).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2446, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
