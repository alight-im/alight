import DocKit

/// DocKit conversion of `PD-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-057 — The generic USB communication-class network driver (DeviceKit.md 6.4, Tarwin.md 21.4)…", path: "tarwin/decisions/pd/pd-057-the-generic-usb-communication-class-network-driver-aedcd782")
enum DecisionPD057TheGenericUsbCommunicationClassNetworkAEDCD782 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The generic USB communication-class network driver (DeviceKit.md 6.4, Tarwin.md 21.4) is `drivers/usb-net` and covers CDC ECM 1.2 and CDC NCM 1.0. It is a class driver in its own process: it holds a `UsbDevice` ring session scoped to the function's two interfaces (`UsbDeviceRingClient`, a transfer region of `UsbNetworkConfiguration.regionBytes`) and serves one network ring pair of `TarwinNetWire` records (one queue, no offloads; the adapter computes nothing). A function is taken from the configuration descriptor (`UsbNetworkFunction`): a communication interface of class 2 with subclass 6 or 13, its Union descriptor naming a data interface (class 10) with a bulk pair, an Ethernet Networking descriptor and, for NCM, the NCM descriptor; anything less is not a function and the driver does not match by vendor. The manifest entry matches `usb.interfaceClass` 2 with `usb.interfaceSubclass` 6 or 13 at score 400, below any vendor driver.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit names the class driver but not its shape. Running over the ring keeps it out of the host controller's process like every other class driver; one queue is all a bulk pair is.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2508, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
