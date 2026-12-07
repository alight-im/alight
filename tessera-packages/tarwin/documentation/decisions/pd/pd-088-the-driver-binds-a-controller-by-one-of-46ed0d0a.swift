import DocKit

/// DocKit conversion of `PD-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-088 — The driver binds a controller by one of two nodes.", path: "tarwin/decisions/pd/pd-088-the-driver-binds-a-controller-by-one-of-46ed0d0a")
enum DecisionPD088TheDriverBindsAControllerBy46ED0D0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The driver binds a controller by one of two nodes. A device whose device descriptor is class E0/01/01 is driven through the device's node, with the whole device in its session's reach, and takes commands addressed to the device (`bmRequestType` 0x20, `wIndex` 0), as the USB transport defines it; its interface nodes are declined, since a session scoped to interfaces may not send a class request to the device. A controller that is one function of a composite device (interface class E0/01/01 under another device class) is driven through its first interface's node and takes commands addressed to that interface (0x21, `wIndex` the interface number) as the transport defines it for a controller inside a composite device. The second, isochronous interface is never a controller of its own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 10.2 publishes a node per device and per interface and leaves to a class driver which it binds; the `UsbDevice` ring's scope rules decide what each node's session can reach.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2584, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
