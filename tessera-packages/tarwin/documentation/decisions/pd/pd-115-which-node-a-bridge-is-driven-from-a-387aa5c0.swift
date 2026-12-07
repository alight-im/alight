import DocKit

/// DocKit conversion of `PD-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-115 — Which node a bridge is driven from.", path: "tarwin/decisions/pd/pd-115-which-node-a-bridge-is-driven-from-a-387aa5c0")
enum DecisionPD115WhichNodeABridgeIsDriven387AA5C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Which node a bridge is driven from. A `UsbDevice` session scoped to interfaces refuses control requests addressed to the device (DeviceKit.md 10.2), and FTDI and CH34x requests are vendor requests to the device, so those chips are bound on the device's node with the device's scope; a CP210x addresses its requests to an interface, so each port is bound on its interface's node and a two-port chip is two ports. Interface nodes repeat the device's vendor and product, so the manifest also matches an FTDI or CH34x interface node; `probe` declines it. (DeviceKit.md 5, 10.2)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2611, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
