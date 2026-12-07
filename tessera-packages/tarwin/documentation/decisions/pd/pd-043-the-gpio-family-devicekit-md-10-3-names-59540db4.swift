import DocKit

/// DocKit conversion of `PD-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-043 — The GPIO family (DeviceKit.md 10.3 names it and says no more) is GPIOBus in…", path: "tarwin/decisions/pd/pd-043-the-gpio-family-devicekit-md-10-3-names-59540db4")
enum DecisionPD043TheGpioFamilyDevicekitMd1059540DB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `GPIO` family (DeviceKit.md 10.3 names it and says no more) is `GPIOBus` in `drivers/gpio`: a controller's driver registers a `GPIOController` (configure, read, write, interrupt and release, by line number); a device's driver gets a `GPIOLineEndpoint` for its one line, which the manager builds as a `GPIOScopedLine` from the node's GPIO resource. A line's interrupt is handed out as an `InterruptSourceBackend`, with the kernel's contract for an interrupt: bound once to a port and key, masked from the notification until completed, notified again while a level holds. A line has one interrupt and stays an input while it has it. Line operations are synchronous.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Scoping follows PD-040: the holder of an endpoint can name no line but its own. Reusing the interrupt contract means a device driver handles a GPIO interrupt and one of its own with the same `InterruptSource` and the same code. DeviceKit.md 10.3 says low-speed bus transfers are asynchronous with completion through ports; a line operation on a memory-mapped controller is one register access and nothing to wait for, and the part that does wait (the interrupt) completes through a port. A controller behind a slow bus (an I2C expander) would need asynchronous line operations, and has no driver here.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2459, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
