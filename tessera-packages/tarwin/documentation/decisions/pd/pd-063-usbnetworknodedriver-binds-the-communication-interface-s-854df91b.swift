import DocKit

/// DocKit conversion of `PD-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-063 — UsbNetworkNodeDriver binds the communication interface's node and serves the function…", path: "tarwin/decisions/pd/pd-063-usbnetworknodedriver-binds-the-communication-interface-s-854df91b")
enum DecisionPD063UsbnetworknodedriverBindsTheCommunicationInterfaceS854DF91B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UsbNetworkNodeDriver` binds the communication interface's node and serves the function whose control interface is that node's `usb.interfaceNumber`; `start` fails with `unsupported` when the node's `UsbDevice` scope does not cover the function's interfaces (PD-061). The interface's ring pair, frame memory and epoch come from the driver runtime (`UsbNetworkEnvironment`), since registering rings with the kernel is the runtime's. Bring-up is bounded: `start` fails with `deviceNotResponding` when the function has not come up after a fixed number of waits without news from the session or a fixed number of turns, and a failed start closes the session and returns the interface's grant. The driver publishes `net.macAddress` as bytes, reports the offloads and link reporting of the function's registration, one queue and a minimum transmission unit of 68. Every low-power target takes the function's transfers off the bus the same way; `suspend` is refused unless the interface is running. `prepareForRemoval` quiesces the function and ends the interface before the device goes. A remote wakeup is logged only, as nothing arms it (PD-060).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 6.4 and 11.2 name the class driver and the family; how the node driver sits between the manager, the USB session and the stack is left to the driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2514, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
