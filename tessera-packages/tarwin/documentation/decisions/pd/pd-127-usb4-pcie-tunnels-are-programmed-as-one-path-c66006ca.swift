import DocKit

/// DocKit conversion of `PD-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-127 — USB4 PCIe tunnels are programmed as one path per direction, hop IDs taken as a pair…", path: "tarwin/decisions/pd/pd-127-usb4-pcie-tunnels-are-programmed-as-one-path-c66006ca")
enum DecisionPD127Usb4PcieTunnelsAreProgrammedAsC66006CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB4 PCIe tunnels are programmed as one path per direction, hop IDs taken as a pair from 8 upward (0 through 7 are the fabric's own). Each leg writes one enabled, flow-controlled hop entry into the input adapter's HOPS space at the tunnel's hop ID, forwarding with the same hop ID until the terminating leg at the far end's PCIe adapter; both ends then get `ADP_PCIE_CS_0` bit 31 set and the device end `ADP_PCIE_CS_1` bit 0, and the tunnel is in force only when the device end's LTSSM reaches L0 inside 100 ms. Any access failure before that releases the hop IDs and leaves nothing programmed in force. Teardown writes dead entries over both directions' legs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 10.2 item 3 requires the router driver to establish PCIe tunnels; the entry layout is the HOPS space's (USB4 specification, cross-checked against the reference implementation). Failing closed matters because a half-programmed path routes PCIe traffic into the fabric with nowhere to go. `TunnelTests` covers end-to-end training through the simulated fabric, refusal without the adapter, hop-ID return on teardown and the entry coding round trip.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2832, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
