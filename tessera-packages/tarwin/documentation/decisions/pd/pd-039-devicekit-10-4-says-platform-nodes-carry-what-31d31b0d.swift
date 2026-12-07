import DocKit

/// DocKit conversion of `PD-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-039 — DeviceKit 10.4 says platform nodes carry what firmware describes but lists no resource…", path: "tarwin/decisions/pd/pd-039-devicekit-10-4-says-platform-nodes-carry-what-31d31b0d")
enum DecisionPD039Devicekit104SaysPlatformNodes31D31B0D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit 10.4 says platform nodes carry what firmware describes but lists no resource kinds for buses. `drivers/platform` adds two: `.i2c(controller:address:tenBit:hertz:)` and `.gpioInterrupt(controller:pin:trigger:activeLow:shared:)`, the controller named by its firmware path. From ACPI they are the `I2cSerialBus` and `GpioInt` descriptors of `_CRS`; a controller name is taken as absolute (from the root when it lacks the prefix, as ACPICA resolves it), and a connection whose name climbs with `^`, or whose address the bus cannot carry, describes nothing, while a descriptor whose own lengths or offsets do not hold refuses the template. SPI, UART and GPIO I/O connections are skipped. In a device tree a node is on an I2C bus when its parent is named `i2c` (optionally `@unit` or `-suffix`, the rule the binding's schema enforces) with one address cell and no size cell; bit 31 of `reg` is a ten-bit address, bit 30 (the board's own address) is not a device; the speed is the parent's `clock-frequency`, or the standard 100 kHz. A GPIO interrupt counts as a described interrupt when a registry slot is checked. For a HID over I2C device (`PNP0C50`/`ACPI0C50` among its identities, or `hid-over-i2c`), `PlatformNode.hidDescriptorRegister` is function 1, revision 1 of `_DSM` interface 3CDFF6F7-4267-4555-AD05-B30A3D8938DE, or `hid-descr-addr`; a value that is not a 16-bit integer is left nil and, for ACPI, reported in the diagnostics. The `_DSM` is evaluated only for devices with that identity. It is a field of the node, not a property.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The HID over I2C class driver cannot start without the register and the bus position, and only firmware has them. Property names are a registered set (DeviceKit A.3) with nothing for this, and the value matters to one driver's runtime rather than to matching. Evaluating a `_DSM` runs firmware code, so it is not run for devices that do not claim the interface. A device tree has no property that marks a bus as I2C; the node name is the one thing the binding fixes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2453, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
