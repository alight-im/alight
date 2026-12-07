import DocKit

/// DocKit conversion of `PD-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-048 — DeviceKit.md 10.3 says every driver needing lines connects to the GPIO family but not…", path: "tarwin/decisions/pd/pd-048-devicekit-md-10-3-says-every-driver-needing-c492c191")
enum DecisionPD048DevicekitMd103SaysEveryC492C191 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit.md 10.3 says every driver needing lines connects to the `GPIO` family but not how a driver learns that its interrupt is a line rather than one of its slot's. `I2CHIDEnvironment.interrupt` answers an `I2CHIDInterruptWiring`: `.slot` with the slot's interrupt, or `.gpio(controller:activeLow:)` naming the controller's node and the polarity firmware gives (the `.gpioInterrupt` resource of PD-039). For the second, `I2CHIDDriver` connects to that node's `GPIO` family, releases any interrupt still claimed on its line, makes the line an input and asks for a level trigger of that polarity even where firmware declares an edge; a controller that cannot detect a level refuses and the driver does not start. The line's interrupt is released when the driver stops or its start fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The HID over I2C protocol defines the interrupt as a level the device holds until everything has been read; with an edge, a report queued behind the one being read raises no new edge and input stops. The endpoint is scoped to the device's one line (PD-043), so a claim found on it can only be that of a predecessor of this driver that ended without stopping (section 19.6), and refusing to start over it would leave the device dead after every driver restart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2499, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
