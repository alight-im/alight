import DocKit

/// DocKit conversion of `PD-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-028 — The 8042 is one driver (PS2ControllerDriver) bound to the keyboard port's firmware node…", path: "tarwin/decisions/pd/pd-028-the-8042-is-one-driver-ps2controllerdriver-bound-to-3a76a436")
enum DecisionPD028The8042IsOneDriverPs2controllerdriver3A76A436 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The 8042 is one driver (`PS2ControllerDriver`) bound to the keyboard port's firmware node (`PNP0303`, `PNP030B`), which carries the I/O ports. The auxiliary port's interrupt, which firmware describes on a second node (`PNP0F13` and relatives), is granted with the controller's slot; that second node gets no driver. The driver publishes one child node per device found and registers the `Input` family on it (`InputFamily` and `InputDeviceEndpoint` in `drivers/input`: the report descriptor, output and feature reports; input reports go on the device's ring). An endpoint answers for the device it was made for only: after an unplug or exchange it reports `deviceRemoved` even when another device sits on the port. An interrupt taken while suspended is the wake: it is completed only after `resume` has read the bytes. Stopping for any reason but removal switches both device ports off; both ports are wake sources until `armWake` says otherwise.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware splits one controller over two nodes, and DeviceKit.md binds one driver per node; two drivers sharing two I/O ports cannot keep the controller's command sequences from interleaving. DeviceKit.md 13.2 names the `Input` family and its ring without giving the family's control interface, and 16.4 leaves to the power service which declared wake events are armed without a call that tells the driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2344, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
