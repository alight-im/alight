import DocKit

/// DocKit conversion of `PD-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-128 — PCIe tunnel approval (DeviceKit.md 10.2 item 3) is the system service's decision behind…", path: "tarwin/decisions/pd/pd-128-pcie-tunnel-approval-devicekit-md-10-2-item-3bbf7427")
enum DecisionPD128PcieTunnelApprovalDevicekitMd103BBF7427 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe tunnel approval (DeviceKit.md 10.2 item 3) is the system service's decision behind the `Usb4TunnelPolicy` protocol: the driver passes the device router's vendor and device identity and route, and never establishes a tunnel by itself. A locked system does not even ask: `systemUnlocked` is checked before `approvePCIeTunnel`, so no prompt can appear while the machine is locked, and refusal or deferral leaves the router in `pendingApproval` with nothing programmed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification makes approval conditional on both user consent and the unlocked state, so the two checks are separate and ordered; folding them into one answer would let a prompt appear on a locked machine. The driver holding no approval state of its own keeps the security decision in one place. `TunnelTests.testThePolicyGatesEveryTunnel` covers refusal, approval, and that a locked system never asks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2833, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
