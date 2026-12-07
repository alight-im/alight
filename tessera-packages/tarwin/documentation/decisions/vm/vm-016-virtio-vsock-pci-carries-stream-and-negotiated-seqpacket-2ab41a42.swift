import DocKit

/// DocKit conversion of `VM-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-016 — virtio-vsock PCI carries stream and negotiated seqpacket packets only between one…", path: "tarwin/decisions/vm/vm-016-virtio-vsock-pci-carries-stream-and-negotiated-seqpacket-2ab41a42")
enum DecisionVM016VirtioVsockPciCarriesStreamAnd2AB41A42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-vsock PCI carries stream and negotiated seqpacket packets only between one immutable guest CID and its grant-scoped host socket switch. The PCI device validates connection-independent wire invariants and the transport-reset event; endpoint connection state, credit and routing stay in the switch. RX, TX and event handoff are atomic under backpressure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio contract separates packet transport from endpoint policy. Binding the switch and CID prevents source spoofing without duplicating per-connection state in the device model.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 326, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
