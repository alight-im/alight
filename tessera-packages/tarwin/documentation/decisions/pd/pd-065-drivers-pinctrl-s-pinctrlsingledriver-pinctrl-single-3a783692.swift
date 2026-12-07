import DocKit

/// DocKit conversion of `PD-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-065 — drivers/pinctrl's PinctrlSingleDriver (pinctrl-single, pinconf-single) touches no…", path: "tarwin/decisions/pd/pd-065-drivers-pinctrl-s-pinctrlsingledriver-pinctrl-single-3a783692")
enum DecisionPD065DriversPinctrlSPinctrlsingledriverPinctrlSingle3A783692 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/pinctrl`'s `PinctrlSingleDriver` (`pinctrl-single`, `pinconf-single`) touches no register in `start` or `stop`: what firmware muxed stays until the manager selects a state, and after a driver restart the manager selects again. States the registers cannot hold (an offset outside the block, a value outside the mask, both pulls at once, a phandle used twice) are not offered and are reported in the driver's log and diagnostics, while the controller's own properties out of shape fail `start` with `unsupported`. A released pin, and a pin only the replaced state held, is set to `pinctrl-single,function-off` when the controller has one and left alone otherwise. A pin is configured only through the encodings of the state that holds it, and never in bit-per-mux mode. Suspending to `off` saves every register and resume writes back those that differ; `idle` and `standby` touch nothing. `pinctrl-single,gpio-range`, the interrupt part of the binding and vendor compatibles are not handled. A flattened device tree is read in one pass and refused, not guessed at, when damaged or over the reader's limits.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The Linux binding defines the properties; the spec leaves lifecycle, power and error behaviour of a platform driver's registers to the driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2516, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
